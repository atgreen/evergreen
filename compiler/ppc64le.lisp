;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Specialized T2 for Linux ppc64le in the EGC1 format. Load after
;;; x64.lisp, regalloc.lisp and template-ppc64le.lisp. This follows
;;; AARCH64-BODY: r3 is the working register and primary result like
;;; X0, r12 the scratch like X9 and r14 a constant temporary like X16.
;;; Allocated values live in the ppc64le register bank. Every exit
;;; restores canonical homes and resumes the pinned T1 body.
;;;
;;; Checked sums and differences compute into r14 and commit with a
;;; move, since Power's overflow bit is sticky. No input is overwritten
;;; before the overflow test, so no exit needs to undo an operation.
(in-package #:egcl.xc)

(defun ppc64le-arithmetic-immediate (c op r n imm)
  ;; R = N op IMM. ADDI takes a signed 16-bit immediate and ANDI. an
  ;; unsigned one. Other values use r14.
  (let ((addend (if (eq op :sub) (- imm) imm)))
    (cond ((and (member op '(:add :sub)) (typep addend '(signed-byte 16)))
           (egcl.abi::ppc-addi c r n addend))
          ((and (eq op :logand) (typep imm '(unsigned-byte 16)))
           (egcl.abi::ppc-andi. c r n imm))
          (t (egcl.abi::ppc-load-constant c 14 (ldb (byte 64 0) imm))
             (egcl.abi::ppc-arithmetic c op r n 14)))))

(defun ppc64le-checked-immediate (c op r a imm overflow)
  ;; r14 = A op IMM for a tagged constant. Adding a positive constant
  ;; overflows exactly when the sum drops below A, and a negative one
  ;; when it rises above. Commit to R only if representable.
  (let ((addend (if (eq op :sub) (- imm) imm)))
    (if (typep addend '(signed-byte 16))
        (egcl.abi::ppc-addi c 14 a addend)
        (progn (egcl.abi::ppc-load-constant c 14 (ldb (byte 64 0) addend))
               (egcl.abi::ppc-add c 14 a 14)))
    (unless (zerop addend)
      (egcl.abi::ppc-cmpd c 14 a)
      (egcl.abi::ppc-branch c (if (plusp addend) :lt :gt) overflow))
    (egcl.abi::ppc-mr c r 14)))

(defun ppc64le-body (g plan)
  (assert (eq (register-plan-target plan) :ppc64le))
  (let* ((c (egcl.abi::make-body-code))
         (core (graph-core g))
         (arity (core-function-arity core))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (rest-p (core-function-rest-p core))
         (frame (egcl.abi::ppc-frame-size homes minimum))
         (argument-registers (argument-registers :ppc64le))
         (arity-error (gensym)) (transfer (gensym))
         (entry-miss (gensym))
         (guards (entry-guards g))
         (facts (flow-facts g guards (remove nil (mapcar #'placement-inline
                                                         (register-plan-placements plan)))))
         (left nil) (right nil)
         (exits nil) (edges nil))
    (assert (<= 0 arity egcl.abi::+home-limit+))
    (assert (<= arity homes egcl.abi::+home-limit+))
    (assert (< frame 32768))
    (labels
        ((label (name) (egcl.abi::mark-label c name))
         (resume (id phase)
           (push (list id phase (egcl.abi::pc c)) (egcl.abi::body-code-resumes c)))
         (branch (condition target) (egcl.abi::ppc-branch c condition target))
         (load-home (r h) (egcl.abi::ppc-home c t r h homes))
         (store-home (h r) (egcl.abi::ppc-home c nil r h homes))
         (register (loc)
           (ecase (car loc) (:scratch 12) (:reg (second loc))))
         (into (r src)
           (ecase (car src)
             ((:scratch :reg)
              (unless (= r (register src)) (egcl.abi::ppc-mr c r (register src))))
             (:slot (load-home r (second src)))
             (:imm (egcl.abi::ppc-load-tagged c r (second src)))))
         (move-one (dst src)
           (unless (equal dst src)
             (ecase (car dst)
               ((:scratch :reg) (into (register dst) src))
               (:slot
                (store-home (second dst) (if (member (car src) '(:reg :scratch))
                                             (register src)
                                             (progn (into 3 src) 3)))))))
         (moves (items) (loop for (dst src) in items do (move-one dst src)))
         (prepare-packet (p count)
           ;; SAVE operations have already spilled. A return only needs to
           ;; protect register operands when its tail exceeds capacity.
           (let ((saved (loop for loc across (placement-before p) for h from 0
                              when (eq (car loc) :reg) collect (list loc (list :slot h))))
                 (ready (gensym)))
             (loop for (reg slot) in saved do (move-one slot reg))
             (egcl.abi::ppc-load-constant c 4 count)
             (egcl.abi::ppc-mr c 3 egcl.abi::+ppc-exec+)
             (egcl.abi::ppc-call-helper c egcl.abi::+exec-prepare+)
             (egcl.abi::ppc-cbz c 3 ready)
             (egcl.abi::ppc-ld c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-storage-error+)
             (egcl.abi::ppc-std c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-pending+)
             (branch :al transfer)
             (label ready)
             (moves saved)))
         (leave-body (status) (egcl.abi::ppc-epilogue c status))
         (guard-target (p)
           (or (cdr (assoc p exits)) (cdar (push (cons p (gensym)) exits))))
         (edge-target (p destination)
           (if (placement-edge p)
               (let ((stub (gensym)))
                 (push (list stub (placement-edge p) destination) edges)
                 stub)
               destination))
         (test-tag (r failure)
           (egcl.abi::ppc-test-bits c r 1)
           (branch :ne failure))
         (pair-check (a b p)
           (cond ((integer-fact-p left)
                  (unless (integer-fact-p right) (test-tag (register b) (guard-target p))))
                 ((integer-fact-p right) (test-tag (register a) (guard-target p)))
                 (t (into 3 a)
                    (egcl.abi::ppc-or c 3 3 (register b))
                    (test-tag 3 (guard-target p)))))
         (binary (op dst a b p)
           (pair-check a b p)
           (let* ((safe (or (eq op :logand) (nth-value 1 (numeric-range op left right))))
                  (ra (if (member (car a) '(:reg :scratch)) (register a) (progn (into 3 a) 3)))
                  ;; Three-operand forms read both inputs before writing,
                  ;; so the result may share a register with either.
                  (r (if (member (car dst) '(:reg :scratch)) (register dst) 3)))
             (cond ((eq (car b) :imm)
                    (let ((imm (* 2 (second b))))
                      (if safe
                          (ppc64le-arithmetic-immediate c op r ra imm)
                          (ppc64le-checked-immediate c op r ra imm (guard-target p)))))
                   (safe (egcl.abi::ppc-arithmetic c op r ra (register b)))
                   (t (egcl.abi::ppc-overflow-check c op ra (register b) (guard-target p))
                      (egcl.abi::ppc-mr c r 14)))
             (move-one dst (list :reg r))))
         (vector-check (vector failure)
           (into 3 vector)
           (egcl.abi::ppc-check-tag c egcl.abi::+heap-tag+ failure)
           (egcl.abi::ppc-layout c 3 egcl.abi::+heap-tag+)
           (egcl.abi::ppc-cmpl-w-imm c 12 egcl.abi::+simple-vector-layout+)
           (branch :ne failure))
         (read-vector (dst vector index p)
           (unless (vector-fact-p left)
             (into 3 vector)
             (egcl.abi::ppc-vector-access c :aref (lambda () (into 12 index)) (guard-target p))
             (return-from read-vector (move-one dst '(:reg 3))))
           (unless (integer-fact-p right) (test-tag (register index) (guard-target p)))
           (let ((v (register vector)) (i (register index)) (r (register dst)))
             (unless (and (vector-fact-p left) (integer-fact-p right)
                          (<= 0 (car right)) (< (cdr right) (cdr left)))
               ;; Unsigned compare with the tagged length at offset 8.
               (egcl.abi::ppc-ld c 14 v (- 8 egcl.abi::+heap-tag+))
               (egcl.abi::ppc-cmpld c i 14)
               (branch :hs (guard-target p)))
             ;; SLDI r14,I,2; ADD r14,r14,V; LD R,16-tag(r14) with the
             ;; tagged index.
             (egcl.abi::ppc-sldi c 14 i 2)
             (egcl.abi::ppc-add c 14 14 v)
             (egcl.abi::ppc-ld c r 14 (- 16 egcl.abi::+heap-tag+))))
         (compare (r value)
           ;; Signed compare of R with a tagged constant.
           (egcl.abi::ppc-cmp-imm c r value))
         (compare-logical (r value)
           (egcl.abi::ppc-load-constant c 14 value)
           (egcl.abi::ppc-cmpld c r 14))
         (deopt (id)
           ;; Count the deoptimization, then resume the pinned T1 body.
           (egcl.abi::ppc-count-deopt c)
           (egcl.abi::ppc-far-branch c 4 id))
         (direct-call (args slot dst id &optional save)
           (let ((tail (egcl.abi::ppc-overflow c args #'into)))
             (moves (parallel-moves (loop for r in argument-registers for src in args
                                          collect (list (list :reg r) src))))
             (egcl.abi::ppc-count c (length args))
             (egcl.abi::ppc-named-dispatch c slot transfer (and tail frame)))
           (cond (save (egcl.abi::ppc-capture c) (resume id 1))
                 (dst (move-one dst '(:reg 3)) (resume id 1))
                 (t (leave-body egcl.abi::+status-normal+)))))
      ;; Prologue identical to T1, so exits can resume its frame.
      (egcl.abi::ppc-mflr c 0)
      (egcl.abi::ppc-std c egcl.abi::+ppc-fp+ egcl.abi::+ppc-sp+ -16)
      (egcl.abi::ppc-std c 0 egcl.abi::+ppc-sp+ -8)
      (egcl.abi::ppc-addi c egcl.abi::+ppc-fp+ egcl.abi::+ppc-sp+ -16)
      (egcl.abi::ppc-frame-to-sp c frame)
      (if minimum
          (egcl.abi::emit-ranged-entry-ppc64le c minimum (1- arity) homes argument-registers
                                               #'store-home arity-error rest-p transfer)
          (progn
            (egcl.abi::ppc-cmpl-imm c 9 arity)
            (branch :ne arity-error)
            (dotimes (i (min 6 arity)) (store-home i (nth i argument-registers)))
            (egcl.abi::ppc-incoming c arity #'store-home)
            (egcl.abi::ppc-li c 0 0)
            (loop for i from arity below homes do (store-home i 0))))
      ;; Entry misses precede any user effects. All canonical homes
      ;; already contain the values expected by the first baseline PC.
      (loop for guard across guards for i from 0
            for register-p = (and (not rest-p) (< i (min 6 (or minimum arity))))
            for r = (if register-p (nth i argument-registers) 12)
            do (when (and guard (not register-p)) (load-home r i))
               (cond ((integer-fact-p guard)
                      (test-tag r entry-miss)
                      (unless (= (car guard) +fix-low+)
                        (compare r (* 2 (car guard)))
                        (branch :lt entry-miss))
                      (unless (= (cdr guard) +fix-high+)
                        (compare r (* 2 (cdr guard)))
                        (branch :gt entry-miss)))
                     ((vector-fact-p guard)
                      (vector-check (list :reg r) entry-miss)
                      (when (plusp (cdr guard))
                        (egcl.abi::ppc-ld c 12 3 (- 8 egcl.abi::+heap-tag+))
                        (compare-logical 12 (* 2 (cdr guard)))
                        (branch :lo entry-miss)))))
      (loop for (p index mode body) in (emission-order plan) for state = (aref facts index) do
        (let* ((n (placement-node p)) (id (ssa-node-id n)) (op (ssa-node-op n))
               (imm (ssa-node-immediate n)) (args (placement-inputs p))
               (a (first args)) (b (second args)) (dst (placement-result p)))
          (let ((inputs (ssa-node-inputs n)))
            (setf left (and state inputs (aref state (ssa-value-home (first inputs))))
                  right (and state (second inputs) (aref state (ssa-value-home (second inputs))))))
          (unless (eq mode :header) (moves (placement-moves p)))
          (if (eq mode :enter)
              (progn (branch :al imm) (label body))
              (unless (member mode '(:repeat :shuffle))
                (when (eq op :label) (label imm))
                (resume id 0)))
          (ecase op
            ((:label :constant))
            (:function
             (egcl.abi::ppc-root-load c 3 egcl.abi::+function-slot+ imm)
             (store-home (ssa-value-home (ssa-node-output n)) 3)
             (move-one dst '(:reg 3)))
            ((:symbol :string :literal)
             ;; Literal roots live in the RW table beside linkage slots.
             (egcl.abi::ppc-root-load c (register dst) (ecase op (:symbol 2) (:string 9) (:literal 10))
                                      imm))
            (:copy (move-one dst a))
            (:nil
             (egcl.abi::ppc-load-nil c 3)
             (move-one dst '(:reg 3)))
            (:numeric-failure
             (egcl.abi::ppc-ld c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-number-error+)
             (egcl.abi::ppc-std c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-pending+)
             (branch :al transfer))
            (:jump (moves (placement-edge p)) (unless (member mode '(:back :repeat)) (branch :al imm)))
            ;; On a tag miss T1 compares the original real operands
            ;; or signals through the linked condition handler.
            ((:exit-ge :branch-real-ge)
             (if (eq mode :shuffle)
                 (when body (label body))
                 (progn
                   (pair-check a b p)
                   (egcl.abi::ppc-cmpd c (register a) (register b))
                   (case mode
                     (:exit (branch :lt body) (moves (placement-edge p)))
                     (:group
                      ;; After the signed exit test the positive distance
                      ;; fits an unsigned word even at opposite fixnum limits.
                      (branch :ge (edge-target p imm))
                      (destructuring-bind (full tail copies) body
                        (into 3 b)
                        (egcl.abi::ppc-subf c 3 (register a) 3)
                        (compare-logical 3 (* copies 2))
                        (branch :hs full)
                        (branch :al tail)))
                     (t (branch :ge (edge-target p imm)))))))
            (:tag-test
             (into 3 a)
             (egcl.abi::ppc-tag-test c (first imm) (lambda () (into 3 b)))
             (move-one dst '(:reg 3)))
            (:fixnum-test
             (into 3 a)
             (egcl.abi::ppc-fixnum-test c (first imm) (second imm) (lambda () (into 3 b)))
             (move-one dst '(:reg 3)))
            (:branch-eq
             (egcl.abi::ppc-cmpd c (register a) (register b))
             (branch :eq (edge-target p imm)))
            (:check-end
             (into 3 a)
             (egcl.abi::ppc-compare-nil c 3)
             (branch :ne arity-error))
            (:branch-nil
             (into 3 a)
             (egcl.abi::ppc-compare-nil c 3)
             (branch :eq (edge-target p imm)))
            (:poll
             ;; Transfer to the original mapped poll if service is requested.
             (unless (eq mode :shuffle)
               ;; LBZ r14,poll_requested(r30)
               (egcl.abi::ppc c (egcl.abi::ppc-d-form 34 14 egcl.abi::+ppc-exec+
                                                      egcl.abi::+exec-poll-requested+))
               (egcl.abi::ppc-cbnz c 14 (guard-target p))))
            ((:add :sub :logand) (binary op dst a b p))
            (:character
             (assert (and (<= 0 imm #x10ffff) (not (<= #xd800 imm #xdfff))))
             (egcl.abi::ppc-load-constant c 3 (logior (ash imm 4) egcl.abi::+character-tag+))
             (move-one dst '(:reg 3)))
            (:char-code
             (into 3 a)
             (egcl.abi::ppc-char-code c (guard-target p))
             (move-one dst '(:reg 3)))
            (:code-char
             (into 3 a)
             (egcl.abi::ppc-code-char c (guard-target p))
             (move-one dst '(:reg 3)))
            ((:char :schar)
             (into 3 a)
             (when (eq op :schar) (egcl.abi::ppc-check-simple-string c (guard-target p)))
             (egcl.abi::ppc-string-ref c (lambda () (into 12 b)) (guard-target p))
             (move-one dst '(:reg 3)))
            (:aref (read-vector dst a b p))
            ((:car :cdr)
             (into 3 a)
             (egcl.abi::ppc-check-tag c egcl.abi::+list-tag+ (guard-target p))
             ;; NIL has two self-referencing fields at the cons offsets.
             (egcl.abi::ppc-ld c 3 3 (- (if (eq op :car) egcl.abi::+car-offset+
                                            egcl.abi::+cdr-offset+)
                                        egcl.abi::+list-tag+))
             (move-one dst '(:reg 3)))
            (:cons
             ;; Exit before either store. T1 owns the mapped allocation
             ;; poll and reloads both operands after possible evacuation.
             (egcl.abi::ppc-ld c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-cons-next+)
             (egcl.abi::ppc-ld c 14 egcl.abi::+ppc-exec+ egcl.abi::+exec-cons-end+)
             (egcl.abi::ppc-cmpd c 3 14)
             (branch :eq (guard-target p))
             (egcl.abi::ppc-std c (register a) 3 egcl.abi::+car-offset+)
             (egcl.abi::ppc-std c (register b) 3 egcl.abi::+cdr-offset+)
             ;; LWSYNC: publish the fields before the new cons itself.
             (egcl.abi::ppc c #x7c2004ac)
             (egcl.abi::ppc-addi c 14 3 egcl.abi::+alignment+)
             (egcl.abi::ppc-std c 14 egcl.abi::+ppc-exec+ egcl.abi::+exec-cons-next+)
             (egcl.abi::ppc-addi c 3 3 egcl.abi::+list-tag+)
             (move-one dst '(:reg 3)))
            (:cons-ref
             (into 3 a)
             (egcl.abi::ppc-check-tag c egcl.abi::+list-tag+ (guard-target p))
             (into 12 b)
             ;; Only tagged 0 and 8, selecting CAR or CDR, stay inline.
             (egcl.abi::ppc-cmpl-imm c 12 16)
             (branch :hi (guard-target p))
             (egcl.abi::ppc-test-bits c 12 15)
             (branch :ne (guard-target p))
             (egcl.abi::ppc-srdi c 12 12 1)
             (egcl.abi::ppc-addi c 14 3 (- egcl.abi::+list-tag+))
             (egcl.abi::ppc-load-indexed c 3 3 14 12)
             (move-one dst '(:reg 3)))
            ((:array-size :svref)
             (into 3 a)
             (egcl.abi::ppc-vector-access c op (lambda () (into 12 b)) (guard-target p))
             (move-one dst '(:reg 3)))
            ((:vector-call :store :svstore :char-store :schar-store)
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             ;; T1 reports a bad sequence, so drop the mode's error slot.
             (egcl.abi::ppc-vector-call c (cond ((not (eq op :vector-call)) op)
                                                ((consp imm) (car imm))
                                                (t imm))
                                        (mapcar #'second args)
                                        homes (guard-target p) transfer)
             (move-one dst '(:reg 3)))
            (:structure
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::ppc-structure c imm (mapcar #'second args) homes (guard-target p) transfer)
             (move-one dst '(:reg 3)))
            ((:bits-single :single-bits)
             (into 3 a)
             (egcl.abi::ppc-single-cast c op (guard-target p))
             (move-one dst '(:reg 3)))
            ((:format :key-call :process-env :install-code :symbol-cell)
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::ppc-buffer-call c (ecase op (:format egcl.abi::+exec-format+)
                                                     (:key-call egcl.abi::+exec-key+)
                                                     (:process-env egcl.abi::+exec-process-env+)
                                                     (:install-code egcl.abi::+exec-install-code+)
                                                     (:symbol-cell egcl.abi::+exec-symbol-cell+))
                                        imm (mapcar #'second args) homes transfer)
             (move-one dst '(:reg 3)))
            (:return-saved
             (egcl.abi::ppc-saved-results c)
             (leave-body egcl.abi::+status-normal+))
            ((:bind-special :write-special :read-special)
             ;; control() takes the key in r7.
             (egcl.abi::ppc-special c op imm (lambda () (into 7 a)) transfer)
             (when (eq op :read-special) (move-one dst '(:reg 3))))
            (:unbind-special
             (egcl.abi::ppc-control c egcl.abi::+ctrl-unbind+ 0 nil))
            ((:pack-arguments :extend-values)
             (if (eq op :pack-arguments)
                 (egcl.abi::ppc-load-constant c 4 imm)
                 (into 4 a))
             (egcl.abi::ppc-mr c 3 egcl.abi::+ppc-exec+)
             (egcl.abi::ppc-call-helper c (if (eq op :pack-arguments)
                                              egcl.abi::+exec-pack+
                                              egcl.abi::+exec-extend-values+))
             (egcl.abi::ppc-cbz c 3 transfer)
             (move-one dst '(:reg 3)))
            (:combine-values
             (destructuring-bind (groups slot) imm
               (egcl.abi::ppc-combine-values c groups slot transfer frame)
               (when slot (resume id 1))))
            (:peek-primary
             (egcl.abi::ppc-peek-primary c)
             (move-one dst '(:reg 3)))
            (:nth-value
             (assert (eq (car a) :slot))
             (egcl.abi::ppc-nth-value c (lambda (r) (into r a)) (guard-target p))
             (move-one dst '(:reg 3)))
            (:pop-value
             (destructuring-bind (item present) (mapcar #'ssa-value-home (ssa-node-packet-outputs n))
               (egcl.abi::ppc-pop-value c item present #'store-home)))
            (:bind-values
             (egcl.abi::ppc-bind-values c (mapcar #'ssa-value-home (ssa-node-packet-outputs n))
                                        #'store-home))
            (:save-call
             (prepare-packet p 0)
             (direct-call args imm nil id t))
            (:forward-call (direct-call args imm nil id))
            (:call
             (if (placement-inline p)
                 (destructuring-bind (site definition operation) (placement-inline p)
                   (assert (= site id))
                   ;; Load the slot and the pinned expected callable, then
                   ;; compare them before the inline body.
                   (egcl.abi::ppc-root-load c 12 5 imm)
                   (egcl.abi::ppc-root-load c 14 6 definition)
                   (egcl.abi::ppc-cmpd c 12 14)
                   (branch :ne (guard-target p))
                   (binary operation dst a b p))
                 (direct-call args imm dst id)))
            ((:return :save-values)
             (when (eq op :save-values) (prepare-packet p 0))
             (egcl.abi::ppc-result-tail c (cdddr args)
                                        (lambda (count) (prepare-packet p count)) #'into)
             (unless args (egcl.abi::ppc-load-nil c 3))
             (moves (parallel-moves
                     (loop for src in args
                           for r in (list egcl.abi::+ppc64le-results-0+ egcl.abi::+ppc64le-results-1+
                                          egcl.abi::+ppc64le-results-2+)
                           collect (list (list :reg r) src))))
             (egcl.abi::ppc-count c (length args))
             (if (eq op :save-values)
                 (egcl.abi::ppc-capture c)
                 (leave-body egcl.abi::+status-normal+))))))
      (when (some #'identity guards)
        (label entry-miss)
        (deopt (ssa-node-id (first (graph-nodes g)))))
      (label arity-error)
      (egcl.abi::ppc-ld c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-arity-error+)
      (egcl.abi::ppc-std c 3 egcl.abi::+ppc-exec+ egcl.abi::+exec-pending+)
      (label transfer)
      (when (find :bind-special (graph-nodes g) :key #'ssa-node-op)
        (egcl.abi::ppc-control c egcl.abi::+ctrl-unwind+ 0 nil))
      (leave-body egcl.abi::+status-transfer+)
      (loop for (stub move-list target) in edges
            do (label stub) (moves move-list) (branch :al target))
      (loop for (p . stub) in exits do
        (label stub)
        ;; No poll until canonical homes are restored. Only dead slots may
        ;; retain old tagged words. The pinned original body owns the next PC.
        (loop for loc across (placement-before p) for i from 0
              when loc do (move-one (list :slot i) loc))
        (deopt (ssa-node-id (placement-node p))))
      (egcl.abi::finish-object c (graph-definition g) (graph-revision g) frame homes arity minimum rest-p))))

(defun specialize-ppc64le (core definition revision observations
                           &key (bank (register-bank :ppc64le)) layout)
  (declare (ignore layout))
  (let* ((g (build-ssa core definition revision))
         (sites (select-inline-sites g observations))
         (plan (allocate-registers g :ppc64le :bank bank :inline-sites sites)))
    (values (ppc64le-body g (verify-register-plan g plan)) plan)))

(setf egcl.abi::*specializer* #'specialize-ppc64le)
