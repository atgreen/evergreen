;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Specialized T2 for Linux s390x. Load after x64.lisp, regalloc.lisp
;;; and template-s390x.lisp. This mirrors X64-BODY: R2 is the working
;;; register and primary result like RAX, R8 is the scratch like R11,
;;; and allocated values live in the s390x register bank. Every exit
;;; restores canonical homes and resumes the pinned T1 body.
(in-package #:egcl.xc)

(defun s390x-body (g plan)
  (assert (eq (register-plan-target plan) :s390x))
  (let* ((c (egcl.abi::make-body-code))
         (core (graph-core g))
         (arity (core-function-arity core))
         (homes (core-function-homes core))
         (minimum (core-function-minimum core))
         (rest-p (core-function-rest-p core))
         (frame (egcl.abi::entry-frame-size homes minimum))
         (argument-registers (argument-registers :s390x))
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
         (fixup (kind destination) (egcl.abi::reference c kind destination))
         (resume (id phase)
           (push (list id phase (egcl.abi::pc c)) (egcl.abi::body-code-resumes c)))
         (branch (mask target) (egcl.abi::s390-branch c mask target))
         (home (h) (egcl.abi::s390-home-disp h homes))
         (register (loc)
           (ecase (car loc) (:scratch 8) (:reg (second loc))))
         (into (r src)
           (ecase (car src)
             ((:scratch :reg)
              (unless (= r (register src)) (egcl.abi::s390-lgr c r (register src))))
             (:slot (egcl.abi::s390-lg c r (home (second src)) egcl.abi::+s390-fp+))
             (:imm
              (let ((bits (ash (second src) 1)))
                (check-type bits (signed-byte 64))
                (egcl.abi::s390-load-constant c r (ldb (byte 64 0) bits))))))
         (move-one (dst src)
           (unless (equal dst src)
             (ecase (car dst)
               ((:scratch :reg) (into (register dst) src))
               (:slot
                (egcl.abi::s390-stg c (if (member (car src) '(:reg :scratch))
                                          (register src)
                                          (progn (into 2 src) 2))
                                    (home (second dst)) egcl.abi::+s390-fp+)))))
         (moves (items) (loop for (dst src) in items do (move-one dst src)))
         (store-home (h r) (egcl.abi::s390-stg c r (home h) egcl.abi::+s390-fp+))
         (prepare-packet (p count)
           ;; SAVE operations have already spilled. A return only needs to
           ;; protect register operands when its tail exceeds capacity.
           (let ((saved (loop for loc across (placement-before p) for h from 0
                              when (eq (car loc) :reg) collect (list loc (list :slot h))))
                 (ready (gensym)))
             (loop for (reg slot) in saved do (move-one slot reg))
             (egcl.abi::s390-load-constant c 3 count)
             (egcl.abi::s390-lgr c 2 13)
             (egcl.abi::s390-call-helper c egcl.abi::+exec-prepare+)
             (egcl.abi::s390-rre c #xb902 2 2)            ; LTGR
             (branch 8 ready)
             (egcl.abi::s390-lg c 2 egcl.abi::+exec-storage-error+ 13)
             (egcl.abi::s390-stg c 2 egcl.abi::+exec-pending+ 13)
             (branch 15 transfer)
             (label ready)
             (moves saved)))
         (leave-body (status) (egcl.abi::s390-epilogue c status))
         (guard-target (p)
           (or (cdr (assoc p exits)) (cdar (push (cons p (gensym)) exits))))
         (edge-target (p destination)
           (if (placement-edge p)
               (let ((stub (gensym)))
                 (push (list stub (placement-edge p) destination) edges)
                 stub)
               destination))
         (test-tag (r failure)
           (egcl.abi::s390-ri c #xa71 r 1)                ; TMLL
           (branch 7 failure))
         (pair-check (a b p)
           (cond ((integer-fact-p left)
                  (unless (integer-fact-p right) (test-tag (register b) (guard-target p))))
                 ((integer-fact-p right) (test-tag (register a) (guard-target p)))
                 (t (into 2 a)
                    (egcl.abi::s390-rre c #xb981 2 (register b)) ; OGR
                    (egcl.abi::s390-ri c #xa71 2 1)
                    (branch 7 (guard-target p)))))
         (arithmetic (op r b)
           ;; Sets the overflow condition for ADD and SUB like the x86-64 flags.
           (if (eq (car b) :imm)
               (let ((imm (* 2 (second b))))
                 (cond ((and (eq op :add) (typep imm '(signed-byte 32)))
                        (egcl.abi::s390-ril c #xc28 r imm))   ; AGFI
                       ((and (eq op :sub) (typep (- imm) '(signed-byte 32)))
                        (egcl.abi::s390-ril c #xc28 r (- imm)))
                       (t
                        ;; R0 is free inside a body and R may be the scratch.
                        (egcl.abi::s390-load-constant c 0 (ldb (byte 64 0) imm))
                        (egcl.abi::s390-rre c (ecase op (:add #xb908) (:sub #xb909) (:logand #xb980))
                                            r 0))))
               (egcl.abi::s390-rre c (ecase op (:add #xb908) (:sub #xb909) (:logand #xb980))
                                   r (register b))))
         (binary (op dst a b p)
           (pair-check a b p)
           (let* ((safe (nth-value 1 (numeric-range op left right)))
                  ;; On overflow the wrapped result and the unchanged RHS
                  ;; reconstruct the old LHS exactly modulo 2^64.
                  (invert (and *undo-overflow* (not safe) (equal dst a) (not (equal a b))))
                  (r (if (or invert (and safe (or (equal a b) (not (equal dst b)))))
                         (register dst) 2)))
             (into r a)
             (arithmetic op r b)
             (cond (invert
                    (let ((cold (gensym)))
                      (branch 1 cold)
                      (push (list cold (ecase op (:add :sub) (:sub :add))
                                  r b (guard-target p)) undo)))
                   ((not safe) (branch 1 (guard-target p))))
             (move-one dst (list :reg r))))
         (vector-check (vector failure)
           (into 2 vector)
           (egcl.abi::s390-check-tag c egcl.abi::+heap-tag+ failure)
           (egcl.abi::s390-layout c 2 egcl.abi::+heap-tag+)
           (egcl.abi::s390-ril c #xc2f 8 egcl.abi::+simple-vector-layout+) ; CLFI
           (branch 7 failure))
         (read-vector (dst vector index p)
           (unless (vector-fact-p left)
             (into 2 vector)
             (egcl.abi::s390-vector-access c :aref (lambda () (into 8 index)) (guard-target p))
             (return-from read-vector (move-one dst '(:reg 2))))
           (unless (integer-fact-p right) (test-tag (register index) (guard-target p)))
           (let ((v (register vector)) (i (register index)) (r (register dst)))
             (unless (and (vector-fact-p left) (integer-fact-p right)
                          (<= 0 (car right)) (< (cdr right) (cdr left)))
               (into 2 vector)
               ;; Unsigned compare with the tagged length at offset 1.
               (egcl.abi::s390-rxy c #xe321 i (- 8 egcl.abi::+heap-tag+) 2) ; CLG
               (branch 10 (guard-target p)))
             ;; LG dst,9(index*4,vector) with the tagged index. R9 holds
             ;; the scaled index because the vector may be in the scratch.
             (egcl.abi::octets c #xeb (logior (ash 9 4) i) 0 2 0 #x0d) ; SLLG R9,I,2
             (egcl.abi::s390-rxy c #xe304 r (- 16 egcl.abi::+heap-tag+) v 9)))
         (compare (r value)
           ;; Signed compare of R with a tagged constant.
           (if (typep value '(signed-byte 32))
               (egcl.abi::s390-ril c #xc2c r value)         ; CGFI
               (progn (egcl.abi::s390-load-constant c 0 (ldb (byte 64 0) value))
                      (egcl.abi::s390-rre c #xb920 r 0))))  ; CGR
         (compare-logical (r value)
           (if (typep value '(unsigned-byte 32))
               (egcl.abi::s390-ril c #xc2e r value)         ; CLGFI
               (progn (egcl.abi::s390-load-constant c 0 value)
                      (egcl.abi::s390-rre c #xb921 r 0))))  ; CLGR
         (deopt (id)
           ;; Count the deoptimization, then resume the pinned T1 body.
           (egcl.abi::octets c #xeb 1 (logior (ash 13 4) (ldb (byte 4 8) egcl.abi::+exec-deopts+))
                             (ldb (byte 8 0) egcl.abi::+exec-deopts+) 0 #x7a) ; AGSI
           (egcl.abi::octets c #x41 #x80 (logior #xd0 (ldb (byte 4 8) egcl.abi::+exec-deopts+))
                             (ldb (byte 8 0) egcl.abi::+exec-deopts+)) ; LA R8
           (egcl.abi::octets c #xc0 #xf4)                 ; BRCL 15
           (fixup 4 id))
         (direct-call (args slot dst id &optional save)
           (let ((tail (egcl.abi::s390-overflow c args #'into)))
             (moves (parallel-moves (loop for r in argument-registers for src in args
                                          collect (list (list :reg r) src))))
             (egcl.abi::s390-count c (length args))
             (egcl.abi::s390-named-dispatch c slot transfer (and tail frame)))
           (cond (save (egcl.abi::s390-capture c) (resume id 1))
                 (dst (move-one dst '(:reg 2)) (resume id 1))
                 (t (leave-body egcl.abi::+status-normal+)))))
      ;; Prologue identical to T1, so exits can resume its frame.
      (egcl.abi::s390-aghi c egcl.abi::+s390-sp+ -16)
      (egcl.abi::s390-stg c egcl.abi::+s390-fp+ 0 egcl.abi::+s390-sp+)
      (egcl.abi::s390-stg c egcl.abi::+s390-link+ 8 egcl.abi::+s390-sp+)
      (egcl.abi::s390-lgr c egcl.abi::+s390-fp+ egcl.abi::+s390-sp+)
      (egcl.abi::s390-ril c #xc28 egcl.abi::+s390-sp+ (- frame))
      (if minimum
          (egcl.abi::emit-ranged-entry-s390x c minimum (1- arity) homes argument-registers
                                             #'store-home arity-error rest-p transfer)
          (progn
            (if (< arity #x8000)
                (egcl.abi::s390-ri c #xa7f 0 arity)       ; CGHI R0
                (egcl.abi::s390-ril c #xc2c 0 arity))     ; CGFI R0
            (branch 7 arity-error)
            (dotimes (i (min 6 arity)) (store-home i (nth i argument-registers)))
            (egcl.abi::s390-incoming c arity #'store-home)
            (when (< arity homes)
              (egcl.abi::s390-lghi c 8 0)
              (loop for i from arity below homes do (store-home i 8)))))
      ;; Entry misses precede any user effects. All canonical homes
      ;; already contain the values expected by the first baseline PC.
      (loop for guard across guards for i from 0
            for register-p = (and (not rest-p) (< i (min 6 (or minimum arity))))
            for r = (if register-p (nth i argument-registers) 8)
            do (when (and guard (not register-p)) (egcl.abi::s390-lg c r (home i) egcl.abi::+s390-fp+))
               (cond ((integer-fact-p guard)
                      (test-tag r entry-miss)
                      (unless (= (car guard) +fix-low+)
                        (compare r (* 2 (car guard)))
                        (branch 4 entry-miss))
                      (unless (= (cdr guard) +fix-high+)
                        (compare r (* 2 (cdr guard)))
                        (branch 2 entry-miss)))
                     ((vector-fact-p guard)
                      (vector-check (list :reg r) entry-miss)
                      (when (plusp (cdr guard))
                        (egcl.abi::s390-lg c 8 (- 8 egcl.abi::+heap-tag+) 2)
                        (compare-logical 8 (* 2 (cdr guard)))
                        (branch 4 entry-miss)))))
      (loop for (p index mode body) in (emission-order plan) for state = (aref facts index) do
        (let* ((n (placement-node p)) (id (ssa-node-id n)) (op (ssa-node-op n))
               (imm (ssa-node-immediate n)) (args (placement-inputs p))
               (a (first args)) (b (second args)) (dst (placement-result p)))
          (let ((inputs (ssa-node-inputs n)))
            (setf left (and state inputs (aref state (ssa-value-home (first inputs))))
                  right (and state (second inputs) (aref state (ssa-value-home (second inputs))))))
          (unless (eq mode :header) (moves (placement-moves p)))
          (if (eq mode :enter)
              (progn (branch 15 imm) (label body))
              (unless (member mode '(:repeat :shuffle))
                (when (eq op :label) (label imm))
                (resume id 0)))
          (ecase op
            ((:label :constant))
            (:function
             (egcl.abi::octets c #xc4 #x28)
             (fixup egcl.abi::+function-slot+ imm)
             (store-home (ssa-value-home (ssa-node-output n)) 2)
             (move-one dst '(:reg 2)))
            ((:symbol :string :literal)
             ;; Literal roots live in the RW table beside linkage slots.
             (egcl.abi::octets c #xc4 (logior (ash (register dst) 4) 8)) ; LGRL
             (fixup (ecase op (:symbol 2) (:string 9) (:literal 10)) imm))
            (:copy (move-one dst a))
            (:nil
             (egcl.abi::s390-lg c 2 egcl.abi::+exec-nil+ 13)
             (move-one dst '(:reg 2)))
            (:numeric-failure
             (egcl.abi::s390-lg c 2 egcl.abi::+exec-number-error+ 13)
             (egcl.abi::s390-stg c 2 egcl.abi::+exec-pending+ 13)
             (branch 15 transfer))
            (:jump (moves (placement-edge p)) (unless (member mode '(:back :repeat)) (branch 15 imm)))
            ;; On a tag miss T1 compares the original real operands
            ;; or signals through the linked condition handler.
            ((:exit-ge :branch-real-ge)
             (if (eq mode :shuffle)
                 (when body (label body))
                 (progn
                   (pair-check a b p)
                   (egcl.abi::s390-rre c #xb920 (register a) (register b)) ; CGR
                   (case mode
                     (:exit (branch 4 body) (moves (placement-edge p)))
                     (:group
                      ;; After the signed exit test the positive distance
                      ;; fits an unsigned word even at opposite fixnum limits.
                      (branch 10 (edge-target p imm))
                      (destructuring-bind (full tail copies) body
                        (into 2 b)
                        (egcl.abi::s390-rre c #xb909 2 (register a)) ; SGR
                        (egcl.abi::s390-ril c #xc2e 2 (* copies 2))  ; CLGFI
                        (branch 10 full)
                        (branch 15 tail)))
                     (t (branch 10 (edge-target p imm)))))))
            (:tag-test
             (into 2 a)
             (egcl.abi::s390-tag-test c (first imm) (lambda () (into 2 b)))
             (move-one dst '(:reg 2)))
            (:fixnum-test
             (into 2 a)
             (egcl.abi::s390-fixnum-test c (first imm) (second imm) (lambda () (into 2 b)))
             (move-one dst '(:reg 2)))
            (:branch-eq
             (egcl.abi::s390-rre c #xb920 (register a) (register b))
             (branch 8 (edge-target p imm)))
            (:check-end
             (into 2 a)
             (egcl.abi::s390-compare-nil c 2)
             (branch 7 arity-error))
            (:branch-nil
             (into 2 a)
             (egcl.abi::s390-compare-nil c 2)
             (branch 8 (edge-target p imm)))
            (:poll
             ;; Transfer to the original mapped poll if service is requested.
             (unless (eq mode :shuffle)
               (let ((d egcl.abi::+exec-poll-requested+))     ; CLI D(R13),0
                 (egcl.abi::octets c #x95 0 (logior #xd0 (ldb (byte 4 8) d)) (ldb (byte 8 0) d)))
               (branch 7 (guard-target p))))
            ((:add :sub :logand) (binary op dst a b p))
            (:character
             (assert (and (<= 0 imm #x10ffff) (not (<= #xd800 imm #xdfff))))
             (egcl.abi::s390-load-constant c 2 (logior (ash imm 4) egcl.abi::+character-tag+))
             (move-one dst '(:reg 2)))
            (:char-code
             (into 2 a)
             (egcl.abi::s390-char-code c (guard-target p))
             (move-one dst '(:reg 2)))
            (:code-char
             (into 2 a)
             (egcl.abi::s390-code-char c (guard-target p))
             (move-one dst '(:reg 2)))
            ((:char :schar)
             (into 2 a)
             (when (eq op :schar) (egcl.abi::s390-check-simple-string c (guard-target p)))
             (egcl.abi::s390-string-ref c (lambda () (into 8 b)) (guard-target p))
             (move-one dst '(:reg 2)))
            (:aref (read-vector dst a b p))
            ((:car :cdr)
             (into 2 a)
             (egcl.abi::s390-check-tag c egcl.abi::+list-tag+ (guard-target p))
             ;; NIL has two self-referencing fields at the cons offsets.
             (egcl.abi::s390-lg c 2 (- (if (eq op :car) egcl.abi::+car-offset+ egcl.abi::+cdr-offset+)
                                       egcl.abi::+list-tag+)
                                2)
             (move-one dst '(:reg 2)))
            (:cons
             ;; Exit before either store. T1 owns the mapped allocation
             ;; poll and reloads both operands after possible evacuation.
             (egcl.abi::s390-lg c 2 egcl.abi::+exec-cons-next+ 13)
             (egcl.abi::s390-rxy c #xe321 2 egcl.abi::+exec-cons-end+ 13) ; CLG
             (branch 8 (guard-target p))
             (egcl.abi::s390-stg c (register a) egcl.abi::+car-offset+ 2)
             (egcl.abi::s390-stg c (register b) egcl.abi::+cdr-offset+ 2)
             (egcl.abi::octets c #xeb egcl.abi::+alignment+
                               (logior (ash 13 4) (ldb (byte 4 8) egcl.abi::+exec-cons-next+))
                               (ldb (byte 8 0) egcl.abi::+exec-cons-next+) 0 #x7a) ; AGSI
             (egcl.abi::s390-aghi c 2 egcl.abi::+list-tag+)
             (move-one dst '(:reg 2)))
            (:cons-ref
             (into 2 a)
             (egcl.abi::s390-check-tag c egcl.abi::+list-tag+ (guard-target p))
             (into 2 a)
             (into 8 b)
             ;; Only tagged 0 and 8, selecting CAR or CDR, stay inline.
             (egcl.abi::s390-ril c #xc2e 8 16)              ; CLGFI
             (branch 2 (guard-target p))
             (egcl.abi::s390-ri c #xa71 8 15)               ; TMLL
             (branch 7 (guard-target p))
             (egcl.abi::octets c #xeb #x88 0 1 0 #x0c)      ; SRLG R8,R8,1
             (egcl.abi::s390-rxy c #xe304 2 (- egcl.abi::+list-tag+) 2 8) ; LG R2,-1(R8,R2)
             (move-one dst '(:reg 2)))
            ((:array-size :svref)
             (into 2 a)
             (egcl.abi::s390-vector-access c op (lambda () (into 8 b)) (guard-target p))
             (move-one dst '(:reg 2)))
            ((:vector-call :store :svstore :char-store :schar-store)
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::s390-vector-call c (if (eq op :vector-call) (if (consp imm) (car imm) imm) op)
                                         (mapcar #'second args) homes (guard-target p) transfer)
             (move-one dst '(:reg 2)))
            (:structure
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::s390-structure c imm (mapcar #'second args) homes (guard-target p) transfer)
             (move-one dst '(:reg 2)))
            ((:bits-single :single-bits)
             (into 2 a)
             (egcl.abi::s390-single-cast c op (guard-target p))
             (move-one dst '(:reg 2)))
            ((:format :key-call :process-env :install-code :symbol-cell)
             (assert (every (lambda (loc) (eq :slot (car loc))) args))
             (egcl.abi::s390-buffer-call c (ecase op (:format egcl.abi::+exec-format+)
                                                      (:key-call egcl.abi::+exec-key+)
                                                      (:process-env egcl.abi::+exec-process-env+)
                                                      (:install-code egcl.abi::+exec-install-code+)
                                                      (:symbol-cell egcl.abi::+exec-symbol-cell+))
                                         imm (mapcar #'second args) homes transfer)
             (move-one dst '(:reg 2)))
            (:return-saved
             (egcl.abi::s390-saved-results c)
             (leave-body egcl.abi::+status-normal+))
            ((:bind-special :write-special :read-special)
             (egcl.abi::s390-special c op imm (lambda () (into 6 a)) transfer)
             (when (eq op :read-special) (move-one dst '(:reg 2))))
            (:unbind-special
             (egcl.abi::s390-control c egcl.abi::+ctrl-unbind+ 0 nil))
            ((:pack-arguments :extend-values)
             (if (eq op :pack-arguments)
                 (egcl.abi::s390-load-constant c 3 imm)
                 (into 3 a))
             (egcl.abi::s390-lgr c 2 13)
             (egcl.abi::s390-call-helper c (if (eq op :pack-arguments)
                                               egcl.abi::+exec-pack+
                                               egcl.abi::+exec-extend-values+))
             (egcl.abi::s390-rre c #xb902 2 2)
             (branch 8 transfer)
             (move-one dst '(:reg 2)))
            (:combine-values
             (destructuring-bind (groups slot) imm
               (egcl.abi::s390-combine-values c groups slot transfer frame)
               (when slot (resume id 1))))
            (:peek-primary
             (egcl.abi::s390-peek-primary c)
             (move-one dst '(:reg 2)))
            (:nth-value
             (assert (eq (car a) :slot))
             (egcl.abi::s390-nth-value c (lambda (r) (into r a)) (guard-target p))
             (move-one dst '(:reg 2)))
            (:pop-value
             (destructuring-bind (item present) (mapcar #'ssa-value-home (ssa-node-packet-outputs n))
               (egcl.abi::s390-pop-value c item present #'store-home)))
            (:bind-values
             (egcl.abi::s390-bind-values c (mapcar #'ssa-value-home (ssa-node-packet-outputs n))
                                         #'store-home))
            (:save-call
             (prepare-packet p 0)
             (direct-call args imm nil id t))
            (:forward-call (direct-call args imm nil id))
            (:call
             (if (placement-inline p)
                 (destructuring-bind (site definition operation) (placement-inline p)
                   (assert (= site id))
                   ;; LGRL R8,slot; CGRL R8,expected; BRCL 7 to the exit.
                   (egcl.abi::octets c #xc4 #x88) (fixup 5 imm)
                   (egcl.abi::octets c #xc6 #x88) (fixup 6 definition)
                   (branch 7 (guard-target p))
                   (binary operation dst a b p))
                 (direct-call args imm dst id)))
            ((:return :save-values)
             (when (eq op :save-values) (prepare-packet p 0))
             (egcl.abi::s390-result-tail c (cdddr args)
                                         (lambda (count) (prepare-packet p count)) #'into)
             (unless args (egcl.abi::s390-lg c 2 egcl.abi::+exec-nil+ 13))
             (moves (parallel-moves
                     (loop for src in args
                           for r in (list egcl.abi::+s390x-results-0+ egcl.abi::+s390x-results-1+
                                          egcl.abi::+s390x-results-2+)
                           collect (list (list :reg r) src))))
             (egcl.abi::s390-count c (length args))
             (if (eq op :save-values)
                 (egcl.abi::s390-capture c)
                 (leave-body egcl.abi::+status-normal+))))))
      (when (some #'identity guards)
        (label entry-miss)
        (deopt (ssa-node-id (first (graph-nodes g)))))
      (label arity-error)
      (egcl.abi::s390-lg c 2 egcl.abi::+exec-arity-error+ 13)
      (egcl.abi::s390-stg c 2 egcl.abi::+exec-pending+ 13)
      (label transfer)
      (when (find :bind-special (graph-nodes g) :key #'ssa-node-op)
        (egcl.abi::s390-control c egcl.abi::+ctrl-unwind+ 0 nil))
      (leave-body egcl.abi::+status-transfer+)
      (loop for (stub move-list target) in edges
            do (label stub) (moves move-list) (branch 15 target))
      (loop for (stub inverse r rhs target) in undo
            do (label stub) (arithmetic inverse r rhs) (branch 15 target))
      (loop for (p . stub) in exits do
        (label stub)
        ;; No poll until canonical homes are restored. Only dead slots may
        ;; retain old tagged words. The pinned original body owns the next PC.
        (loop for loc across (placement-before p) for i from 0
              when loc do (move-one (list :slot i) loc))
        (deopt (ssa-node-id (placement-node p))))
      (egcl.abi::finish-object c (graph-definition g) (graph-revision g) frame homes arity minimum rest-p))))

(defun specialize-s390x (core definition revision observations
                         &key (bank (register-bank :s390x)) layout)
  (declare (ignore layout))
  (let* ((g (build-ssa core definition revision))
         (sites (select-inline-sites g observations))
         (plan (allocate-registers g :s390x :bank bank :inline-sites sites)))
    (values (s390x-body g (verify-register-plan g plan)) plan)))

(setf egcl.abi::*specializer* #'specialize-s390x)
