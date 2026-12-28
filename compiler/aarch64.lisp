;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Specialized T2 for Linux AArch64 in the EGC1 format. Load after
;;; x64.lisp, regalloc.lisp and template-arm64.lisp. This mirrors
;;; S390X-BODY: X0 is the working register and primary result like R2,
;;; X9 the scratch like R8 and X16 a constant temporary like R0.
;;; Allocated values live in the AArch64 register bank. Every exit
;;; restores canonical homes and resumes the pinned T1 body.
(in-package #:egcl.xc)

(defun a64-adds-imm (c rd rn imm)
  ;; ADDS or SUBS with a 12-bit immediate. Sets V like the register form.
  (assert (< (abs imm) 4096))
  (egcl.abi::a64 c (logior (if (minusp imm) #xf1000000 #xb1000000)
                           (ash (abs imm) 10) (ash rn 5) rd)))

(defun aarch64-body (g plan)
  (assert (eq (register-plan-target plan) :aarch64))
  (let* ((c (egcl.abi::make-body-code))
         (core (graph-core g))
         (arity (core-function-arity core))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (rest-p (core-function-rest-p core))
         (frame (egcl.abi::entry-frame-size homes minimum))
         (argument-registers (argument-registers :aarch64))
         (arity-error (gensym)) (transfer (gensym))
         (entry-miss (gensym))
         (guards (entry-guards g))
         (facts (flow-facts g guards (remove nil (mapcar #'placement-inline
                                                         (register-plan-placements plan)))))
         (left nil) (right nil)
         (exits nil) (edges nil) (undo nil))
    (assert (<= 0 arity egcl.abi::+home-limit+))
    (assert (<= arity homes egcl.abi::+home-limit+))
    (labels
        ((label (name) (egcl.abi::mark-label c name))
         (resume (id phase)
           (push (list id phase (egcl.abi::pc c)) (egcl.abi::body-code-resumes c)))
         (branch (condition target) (egcl.abi::a64-branch c condition target))
         (load-home (r h) (egcl.abi::a64-home c t r h homes))
         (store-home (h r) (egcl.abi::a64-home c nil r h homes))
         (register (loc)
           (ecase (car loc) (:scratch 9) (:reg (second loc))))
         (into (r src)
           (ecase (car src)
             ((:scratch :reg)
              (unless (= r (register src)) (egcl.abi::a64-mov c r (register src))))
             (:slot (load-home r (second src)))
             (:imm (egcl.abi::a64-load-tagged c r (second src)))))
         (move-one (dst src)
           (unless (equal dst src)
             (ecase (car dst)
               ((:scratch :reg) (into (register dst) src))
               (:slot
                (store-home (second dst) (if (member (car src) '(:reg :scratch))
                                             (register src)
                                             (progn (into 0 src) 0)))))))
         (moves (items) (loop for (dst src) in items do (move-one dst src)))
         (prepare-packet (p count)
           ;; SAVE operations have already spilled. A return only needs to
           ;; protect register operands when its tail exceeds capacity.
           (let ((saved (loop for loc across (placement-before p) for h from 0
                              when (eq (car loc) :reg) collect (list loc (list :slot h))))
                 (ready (gensym)))
             (loop for (reg slot) in saved do (move-one slot reg))
             (egcl.abi::a64-load-constant c 1 count)
             (egcl.abi::a64-mov c 0 egcl.abi::+a64-exec+)
             (egcl.abi::a64-call-helper c egcl.abi::+exec-prepare+)
             (egcl.abi::a64-cbz c 0 ready)
             (egcl.abi::a64-ldr c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-storage-error+)
             (egcl.abi::a64-str c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-pending+)
             (branch :al transfer)
             (label ready)
             (moves saved)))
         (leave-body (status) (egcl.abi::a64-epilogue c status))
         (guard-target (p)
           (or (cdr (assoc p exits)) (cdar (push (cons p (gensym)) exits))))
         (edge-target (p destination)
           (if (placement-edge p)
               (let ((stub (gensym)))
                 (push (list stub (placement-edge p) destination) edges)
                 stub)
               destination))
         (test-tag (r failure)
           (egcl.abi::a64-tst-imm c r 1)
           (branch :ne failure))
         (pair-check (a b p)
           (cond ((integer-fact-p left)
                  (unless (integer-fact-p right) (test-tag (register b) (guard-target p))))
                 ((integer-fact-p right) (test-tag (register a) (guard-target p)))
                 (t (into 0 a)
                    (egcl.abi::a64-orr c 0 0 (register b))
                    (test-tag 0 (guard-target p)))))
         (arithmetic (op r b)
           ;; ADDS and SUBS set V like the x86-64 overflow flag.
           (if (eq (car b) :imm)
               (let ((imm (* 2 (second b))))
                 (cond ((and (eq op :add) (< (abs imm) 4096)) (a64-adds-imm c r r imm))
                       ((and (eq op :sub) (< (abs imm) 4096)) (a64-adds-imm c r r (- imm)))
                       (t
                        ;; X16 is free inside a body and R may be the scratch.
                        (egcl.abi::a64-load-constant c 16 (ldb (byte 64 0) imm))
                        (register-arithmetic op r 16))))
               (register-arithmetic op r (register b))))
         (register-arithmetic (op r b)
           (ecase op
             (:add (egcl.abi::a64-adds c r r b))
             (:sub (egcl.abi::a64-subs c r r b))
             (:logand (egcl.abi::a64-and c r r b))))
         (binary (op dst a b p)
           (pair-check a b p)
           (let* ((safe (nth-value 1 (numeric-range op left right)))
                  ;; On overflow the wrapped result and the unchanged RHS
                  ;; reconstruct the old LHS exactly modulo 2^64.
                  (invert (and *undo-overflow* (not safe) (equal dst a) (not (equal a b))))
                  (r (if (or invert (and safe (or (equal a b) (not (equal dst b)))))
                         (register dst) 0)))
             (into r a)
             (arithmetic op r b)
             (cond (invert
                    (let ((cold (gensym)))
                      (branch :vs cold)
                      (push (list cold (ecase op (:add :sub) (:sub :add))
                                  r b (guard-target p)) undo)))
                   ((not safe) (branch :vs (guard-target p))))
             (move-one dst (list :reg r))))
         (vector-check (vector failure)
           (into 0 vector)
           (egcl.abi::a64-check-tag c egcl.abi::+heap-tag+ failure)
           (egcl.abi::a64-layout c 0 egcl.abi::+heap-tag+)
           (egcl.abi::a64-cmp-w-imm c 9 egcl.abi::+simple-vector-layout+)
           (branch :ne failure))
         (read-vector (dst vector index p)
           (unless (vector-fact-p left)
             (into 0 vector)
             (egcl.abi::a64-vector-access c :aref (lambda () (into 9 index)) (guard-target p))
             (return-from read-vector (move-one dst '(:reg 0))))
           (unless (integer-fact-p right) (test-tag (register index) (guard-target p)))
           (let ((v (register vector)) (i (register index)) (r (register dst)))
             (unless (and (vector-fact-p left) (integer-fact-p right)
                          (<= 0 (car right)) (< (cdr right) (cdr left)))
               ;; Unsigned compare with the tagged length at offset 8.
               (egcl.abi::a64-ldr c 16 v (- 8 egcl.abi::+heap-tag+))
               (egcl.abi::a64-cmp c i 16)
               (branch :hs (guard-target p)))
             ;; ADD X16,V,I,LSL #2; LDR R,[X16,#16-tag] with the tagged index.
             (egcl.abi::a64 c (logior #x8b000810 (ash i 16) (ash v 5)))
             (egcl.abi::a64-ldr c r 16 (- 16 egcl.abi::+heap-tag+))))
         (compare (r value)
           ;; Signed compare of R with a tagged constant.
           (egcl.abi::a64-cmp-imm c r value))
         (compare-logical (r value)
           (egcl.abi::a64-load-constant c 16 value)
           (egcl.abi::a64-cmp c r 16))
         (deopt (id)
           ;; Count the deoptimization, then resume the pinned T1 body.
           (egcl.abi::a64-count-deopt c)
           (egcl.abi::a64-far-branch c 4 id))
         (direct-call (args slot dst id &optional save)
           (let ((tail (egcl.abi::a64-overflow c args #'into)))
             (moves (parallel-moves (loop for r in argument-registers for src in args
                                          collect (list (list :reg r) src))))
             (egcl.abi::a64-count c (length args))
             (egcl.abi::a64-named-dispatch c slot transfer (and tail frame)))
           (cond (save (egcl.abi::a64-capture c) (resume id 1))
                 (dst (move-one dst '(:reg 0)) (resume id 1))
                 (t (leave-body egcl.abi::+status-normal+)))))
      ;; Prologue identical to T1, so exits can resume its frame.
      (egcl.abi::a64 c #xa9bf7bfd)                       ; STP X29,X30,[SP,#-16]!
      (egcl.abi::a64-mov c egcl.abi::+a64-fp+ egcl.abi::+a64-sp+)
      (egcl.abi::a64-movz c 16 (floor frame 16))
      (egcl.abi::a64 c #xcb3073ff)                       ; SUB SP,SP,X16,UXTX#4
      (if minimum
          (egcl.abi::emit-ranged-entry-arm64 c minimum (1- arity) homes argument-registers
                                             #'store-home arity-error rest-p transfer)
          (progn
            (egcl.abi::a64-cmp-imm c 6 arity)
            (branch :ne arity-error)
            (dotimes (i (min 6 arity)) (store-home i (nth i argument-registers)))
            (egcl.abi::a64-incoming c arity #'store-home)
            (loop for i from arity below homes do (store-home i egcl.abi::+a64-zr+))))
      ;; Entry misses precede any user effects. All canonical homes
      ;; already contain the values expected by the first baseline PC.
      (loop for guard across guards for i from 0
            for register-p = (and (not rest-p) (< i (min 6 (or minimum arity))))
            for r = (if register-p (nth i argument-registers) 9)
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
                        (egcl.abi::a64-ldr c 9 0 (- 8 egcl.abi::+heap-tag+))
                        (compare-logical 9 (* 2 (cdr guard)))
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
             (egcl.abi::a64-root-load c 0 egcl.abi::+function-slot+ imm)
             (store-home (ssa-value-home (ssa-node-output n)) 0)
             (move-one dst '(:reg 0)))
            ((:symbol :string :literal)
             ;; Literal roots live in the RW table beside linkage slots.
             (egcl.abi::a64-root-load c (register dst) (ecase op (:symbol 2) (:string 9) (:literal 10))
                                      imm))
            (:copy (move-one dst a))
            (:nil
             (egcl.abi::a64-load-nil c 0)
             (move-one dst '(:reg 0)))
            (:numeric-failure
             (egcl.abi::a64-ldr c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-number-error+)
             (egcl.abi::a64-str c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-pending+)
             (branch :al transfer))
            (:jump (moves (placement-edge p)) (unless (member mode '(:back :repeat)) (branch :al imm)))
            ;; On a tag miss T1 compares the original real operands
            ;; or signals through the linked condition handler.
            ((:exit-ge :branch-real-ge)
             (if (eq mode :shuffle)
                 (when body (label body))
                 (progn
                   (pair-check a b p)
                   (egcl.abi::a64-cmp c (register a) (register b))
                   (case mode
                     (:exit (branch :lt body) (moves (placement-edge p)))
                     (:group
                      ;; After the signed exit test the positive distance
                      ;; fits an unsigned word even at opposite fixnum limits.
                      (branch :ge (edge-target p imm))
                      (destructuring-bind (full tail copies) body
                        (into 0 b)
                        (egcl.abi::a64-sub c 0 0 (register a))
                        (compare-logical 0 (* copies 2))
                        (branch :hs full)
                        (branch :al tail)))
                     (t (branch :ge (edge-target p imm)))))))
            (:tag-test
             (into 0 a)
             (egcl.abi::a64-tag-test c (first imm) (lambda () (into 0 b)))
             (move-one dst '(:reg 0)))
            (:fixnum-test
             (into 0 a)
             (egcl.abi::a64-fixnum-test c (first imm) (second imm) (lambda () (into 0 b)))
             (move-one dst '(:reg 0)))
            (:branch-eq
             (egcl.abi::a64-cmp c (register a) (register b))
             (branch :eq (edge-target p imm)))
            (:check-end
             (into 0 a)
             (egcl.abi::a64-compare-nil c 0)
             (branch :ne arity-error))
            (:branch-nil
             (into 0 a)
             (egcl.abi::a64-compare-nil c 0)
             (branch :eq (edge-target p imm)))
            (:poll
             ;; Transfer to the original mapped poll if service is requested.
             (unless (eq mode :shuffle)
               (egcl.abi::a64-ldrb c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-poll-requested+)
               (egcl.abi::a64-cbnz c 16 (guard-target p))))
            ((:add :sub :logand) (binary op dst a b p))
            (:character
             (assert (and (<= 0 imm #x10ffff) (not (<= #xd800 imm #xdfff))))
             (egcl.abi::a64-load-constant c 0 (logior (ash imm 4) egcl.abi::+character-tag+))
             (move-one dst '(:reg 0)))
            (:char-code
             (into 0 a)
             (egcl.abi::a64-char-code c (guard-target p))
             (move-one dst '(:reg 0)))
            (:code-char
             (into 0 a)
             (egcl.abi::a64-code-char c (guard-target p))
             (move-one dst '(:reg 0)))
            ((:char :schar)
             (into 0 a)
             (when (eq op :schar) (egcl.abi::a64-check-simple-string c (guard-target p)))
             (egcl.abi::a64-string-ref c (lambda () (into 9 b)) (guard-target p))
             (move-one dst '(:reg 0)))
            (:aref (read-vector dst a b p))
            ((:car :cdr)
             (into 0 a)
             (egcl.abi::a64-check-tag c egcl.abi::+list-tag+ (guard-target p))
             ;; NIL has two self-referencing fields at the cons offsets.
             (egcl.abi::a64-ldr c 0 0 (- (if (eq op :car) egcl.abi::+car-offset+
                                             egcl.abi::+cdr-offset+)
                                         egcl.abi::+list-tag+))
             (move-one dst '(:reg 0)))
            (:cons
             ;; Exit before either store. T1 owns the mapped allocation
             ;; poll and reloads both operands after possible evacuation.
             (egcl.abi::a64-ldr c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-cons-next+)
             (egcl.abi::a64-ldr c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-cons-end+)
             (egcl.abi::a64-cmp c 0 16)
             (branch :eq (guard-target p))
             (egcl.abi::a64-str c (register a) 0 egcl.abi::+car-offset+)
             (egcl.abi::a64-str c (register b) 0 egcl.abi::+cdr-offset+)
             (egcl.abi::a64-store-barrier c)
             (egcl.abi::a64-add-imm c 16 0 egcl.abi::+alignment+)
             (egcl.abi::a64-str c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-cons-next+)
             (egcl.abi::a64-add-imm c 0 0 egcl.abi::+list-tag+)
             (move-one dst '(:reg 0)))
            (:cons-ref
             (into 0 a)
             (egcl.abi::a64-check-tag c egcl.abi::+list-tag+ (guard-target p))
             (into 9 b)
             ;; Only tagged 0 and 8, selecting CAR or CDR, stay inline.
             (egcl.abi::a64-cmp-imm c 9 16)
             (branch :hi (guard-target p))
             (egcl.abi::a64-tst-imm c 9 15)
             (branch :ne (guard-target p))
             (egcl.abi::a64-lsr c 9 9 1)
             (egcl.abi::a64-add-imm c 16 0 (- egcl.abi::+list-tag+))
             (egcl.abi::a64-load-indexed c 3 0 16 9)
             (move-one dst '(:reg 0)))
            ((:array-size :svref)
             (into 0 a)
             (egcl.abi::a64-vector-access c op (lambda () (into 9 b)) (guard-target p))
             (move-one dst '(:reg 0)))
            ((:vector-call :store :svstore :char-store :schar-store)
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::a64-vector-call c (if (eq op :vector-call) (if (consp imm) (car imm) imm) op)
                                        (mapcar #'second args) homes (guard-target p) transfer)
             (move-one dst '(:reg 0)))
            (:structure
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::a64-structure c imm (mapcar #'second args) homes (guard-target p) transfer)
             (move-one dst '(:reg 0)))
            ((:bits-single :single-bits)
             (into 0 a)
             (egcl.abi::a64-single-cast c op (guard-target p))
             (move-one dst '(:reg 0)))
            ((:format :key-call :process-env :install-code :symbol-cell)
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::a64-buffer-call c (ecase op (:format egcl.abi::+exec-format+)
                                                     (:key-call egcl.abi::+exec-key+)
                                                     (:process-env egcl.abi::+exec-process-env+)
                                                     (:install-code egcl.abi::+exec-install-code+)
                                                     (:symbol-cell egcl.abi::+exec-symbol-cell+))
                                        imm (mapcar #'second args) homes transfer)
             (move-one dst '(:reg 0)))
            (:return-saved
             (egcl.abi::a64-saved-results c)
             (leave-body egcl.abi::+status-normal+))
            ((:bind-special :write-special :read-special)
             (egcl.abi::a64-special c op imm (lambda () (into 4 a)) transfer)
             (when (eq op :read-special) (move-one dst '(:reg 0))))
            (:unbind-special
             (egcl.abi::a64-control c egcl.abi::+ctrl-unbind+ 0 nil))
            ((:pack-arguments :extend-values)
             (if (eq op :pack-arguments)
                 (egcl.abi::a64-load-constant c 1 imm)
                 (into 1 a))
             (egcl.abi::a64-mov c 0 egcl.abi::+a64-exec+)
             (egcl.abi::a64-call-helper c (if (eq op :pack-arguments)
                                              egcl.abi::+exec-pack+
                                              egcl.abi::+exec-extend-values+))
             (egcl.abi::a64-cbz c 0 transfer)
             (move-one dst '(:reg 0)))
            (:combine-values
             (destructuring-bind (groups slot) imm
               (egcl.abi::a64-combine-values c groups slot transfer frame)
               (when slot (resume id 1))))
            (:peek-primary
             (egcl.abi::a64-peek-primary c)
             (move-one dst '(:reg 0)))
            (:nth-value
             (assert (eq (car a) :slot))
             (egcl.abi::a64-nth-value c (lambda (r) (into r a)) (guard-target p))
             (move-one dst '(:reg 0)))
            (:pop-value
             (destructuring-bind (item present) (mapcar #'ssa-value-home (ssa-node-packet-outputs n))
               (egcl.abi::a64-pop-value c item present #'store-home)))
            (:bind-values
             (egcl.abi::a64-bind-values c (mapcar #'ssa-value-home (ssa-node-packet-outputs n))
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
                   (egcl.abi::a64-root-load c 9 5 imm)
                   (egcl.abi::a64-root-load c 16 6 definition)
                   (egcl.abi::a64-cmp c 9 16)
                   (branch :ne (guard-target p))
                   (binary operation dst a b p))
                 (direct-call args imm dst id)))
            ((:return :save-values)
             (when (eq op :save-values) (prepare-packet p 0))
             (egcl.abi::a64-result-tail c (cdddr args)
                                        (lambda (count) (prepare-packet p count)) #'into)
             (unless args (egcl.abi::a64-load-nil c 0))
             (moves (parallel-moves
                     (loop for src in args
                           for r in (list egcl.abi::+arm64-results-0+ egcl.abi::+arm64-results-1+
                                          egcl.abi::+arm64-results-2+)
                           collect (list (list :reg r) src))))
             (egcl.abi::a64-count c (length args))
             (if (eq op :save-values)
                 (egcl.abi::a64-capture c)
                 (leave-body egcl.abi::+status-normal+))))))
      (when (some #'identity guards)
        (label entry-miss)
        (deopt (ssa-node-id (first (graph-nodes g)))))
      (label arity-error)
      (egcl.abi::a64-ldr c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-arity-error+)
      (egcl.abi::a64-str c 0 egcl.abi::+a64-exec+ egcl.abi::+exec-pending+)
      (label transfer)
      (when (find :bind-special (graph-nodes g) :key #'ssa-node-op)
        (egcl.abi::a64-control c egcl.abi::+ctrl-unwind+ 0 nil))
      (leave-body egcl.abi::+status-transfer+)
      (loop for (stub move-list target) in edges
            do (label stub) (moves move-list) (branch :al target))
      (loop for (stub inverse r rhs target) in undo
            do (label stub) (arithmetic inverse r rhs) (branch :al target))
      (loop for (p . stub) in exits do
        (label stub)
        ;; No poll until canonical homes are restored. Only dead slots may
        ;; retain old tagged words. The pinned original body owns the next PC.
        (loop for loc across (placement-before p) for i from 0
              when loc do (move-one (list :slot i) loc))
        (deopt (ssa-node-id (placement-node p))))
      (egcl.abi::finish-object c (graph-definition g) (graph-revision g) frame homes arity minimum rest-p))))

(defun specialize-aarch64 (core definition revision observations
                           &key (bank (register-bank :aarch64)) layout)
  (declare (ignore layout))
  (let* ((g (build-ssa core definition revision))
         (sites (select-inline-sites g observations))
         (plan (allocate-registers g :aarch64 :bank bank :inline-sites sites)))
    (values (aarch64-body g (verify-register-plan g plan)) plan)))

(setf egcl.abi::*specializer* #'specialize-aarch64)
