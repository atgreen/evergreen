;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bridge the assigned graph to the EGC1 ppc64le object and map writer.
;;; Load after assign.lisp and template-ppc64le.lisp. This follows
;;; assigned-aarch64.lisp register for register: r3 is the reserved
;;; working register like X0 and r12 the cycle and index scratch like
;;; X9. r14 and r15 sit outside the register bank; r14 holds a second
;;; operand loaded from a slot or an arithmetic result, and r15 carries
;;; a ranged frame's raw count. Template operations still see canonical
;;; homes. Values stay in registers only across selected operations and
;;; the moves between them.
;;;
;;; Power has no overflow flag that a later branch can test without
;;; clearing the sticky summary bit first, so checked sums and
;;; differences go to r14 (PPC-OVERFLOW-CHECK) and commit with a move.
;;; Their inputs are never overwritten, and no overflow edge needs to
;;; invert an operation.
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

(defun ppc64le-assigned-register (loc)
  (case (first loc) (:reg (second loc)) (:scratch 12)))

(defun ppc64le-assigned-slot (loc homes)
  (ecase (first loc) (:slot (second loc)) (:spill (+ homes (second loc)))))

(defun encode-assigned-move-ppc64le (c homes load store dst src)
  ;; r12 may be holding the saved side of a parallel copy cycle. Use the
  ;; separately reserved r3 for a memory-to-memory copy.
  (unless (equal dst src)
    (let ((d (ppc64le-assigned-register dst)) (s (ppc64le-assigned-register src)))
      (cond ((eq (first src) :immediate)
             (let ((r (or d 3)))
               ;; Immediate sources are mathematical; add the tag here.
               (egcl.abi::ppc-load-tagged c r (second src))
               (unless d (funcall store (ppc64le-assigned-slot dst homes) r))))
            ((and d s) (egcl.abi::ppc-mr c d s))
            (d (funcall load d (ppc64le-assigned-slot src homes)))
            (t (unless s (funcall load 3 (ppc64le-assigned-slot src homes)))
               (funcall store (ppc64le-assigned-slot dst homes) (or s 3)))))))

(defun encode-assigned-single-ppc64le (machine choice c homes load store bad-number)
  ;; Unboxed singles live in f2-f31 in the double format Power keeps
  ;; them in. A tagged single keeps its bits in the high word and the
  ;; immediate tag in the entire low word. The bits pass through the
  ;; protected zone below SP, as in the T1 template.
  (multiple-value-bind (inputs dst) (single-locations machine choice)
    (let* ((op (instruction-op (machine-op-source (single-placement-op choice))))
           (output (single-placement-result choice))
           (r (or output 0)))
      (flet ((input (i)
               (let ((reg (nth i (single-placement-inputs choice))))
                 (when (logbitp i (single-placement-loads choice))
                   (encode-assigned-move-ppc64le c homes load store '(:reg 3) (nth i inputs))
                   (egcl.abi::ppc-cmpl-w-imm c 3 egcl.abi::+single-tag+)
                   (egcl.abi::ppc-branch c :ne bad-number)
                   (egcl.abi::ppc-srdi c 14 3 32)
                   (egcl.abi::ppc-stw c 14 egcl.abi::+ppc-sp+ -8)
                   ;; LFS freg,-8(r1)
                   (egcl.abi::ppc c (egcl.abi::ppc-d-form 48 reg egcl.abi::+ppc-sp+
                                                          (egcl.abi::ppc-s16 -8))))
                 reg)))
        (let ((a (input 0)) (b (input 1)) (number (gensym)))
          ;; Keep an operand the result overwrites in f0 or f1, which
          ;; hold no singles, for the fault check. FMR f0/f1,operand.
          (when (= r a) (egcl.abi::ppc c (logior #xfc000090 (ash a 11))))
          (when (= r b) (egcl.abi::ppc c (logior #xfc200090 (ash b 11))))
          (egcl.abi::ppc c (ecase op
                             ;; FADDS r,a,b and FMULS r,a,b.
                             (:single-add (logior #xec00002a (ash r 21) (ash a 16) (ash b 11)))
                             (:single-mul (logior #xec000032 (ash r 21) (ash a 16) (ash b 6)))))
          ;; Only further ADD/MUL operations consume the raw register.
          ;; Canonicalize each tagged result, including recovery copies.
          ;; STFS r,-8(r1); LWZ r14,-8(r1); FCMPU cr0,r,r.
          (egcl.abi::ppc c (egcl.abi::ppc-d-form 52 r egcl.abi::+ppc-sp+ (egcl.abi::ppc-s16 -8)))
          (egcl.abi::ppc-lwz c 14 egcl.abi::+ppc-sp+ -8)
          (flet ((operand (reg)
                   ;; STFS reg,-16(r1); LWZ r0,-16(r1); then drop the sign.
                   (lambda ()
                     (egcl.abi::ppc c (egcl.abi::ppc-d-form 52 reg egcl.abi::+ppc-sp+
                                                            (egcl.abi::ppc-s16 -16)))
                     (egcl.abi::ppc-lwz c 0 egcl.abi::+ppc-sp+ -16)
                     (egcl.abi::ppc-abs-single c 0 0 0))))
            (egcl.abi::ppc-single-fault-check c (operand (if (= r a) 0 a))
                                              (operand (if (= r b) 1 b)) bad-number))
          (egcl.abi::ppc c (logior #xfc000000 (ash r 16) (ash r 11)))
          (egcl.abi::ppc-branch c :nu number)
          (egcl.abi::ppc-lis c 14 #x7fc0)                ; canonical NaN
          (egcl.abi::mark-label c number)
          (egcl.abi::ppc-sldi c 3 14 32)
          (egcl.abi::ppc-ori c 3 3 egcl.abi::+single-tag+)
          (encode-assigned-move-ppc64le c homes load store dst '(:reg 3))
          t)))))

(defun ppc64le-vector-read (c owner index result)
  ;; LDX result,owner+16-tag,index*4 with the tagged index scaled in r12.
  (egcl.abi::ppc-sldi c 12 index 2)
  (egcl.abi::ppc-addi c 14 owner (- 16 egcl.abi::+heap-tag+))
  (egcl.abi::ppc-load-indexed c 3 result 14 12))

(defun ppc64le-test-fixnum (c reg failure)
  (egcl.abi::ppc-test-bits c reg 1)
  (egcl.abi::ppc-branch c :ne failure))

(defun encode-assigned-operation-ppc64le (machine op c load store)
  ;; Pruning keeps a dead site for recovery but removes its operands.
  (when (eq (machine-op-opcode op) :dead)
    (return-from encode-assigned-operation-ppc64le))
  (let* ((plan (machine-function-assignment machine))
         (homes (core-function-homes (cfg-core (machine-function-cfg machine))))
         (point (gethash op (live-plan-positions (machine-function-liveness machine))))
         (dst (assigned-location plan (first (machine-op-outputs op)) (+ point 2)))
         (inputs (loop for name in (machine-op-inputs op)
                       collect (assigned-location plan name point)))
         (lhs (first inputs)) (rhs (second inputs))
         (code (machine-op-opcode op)) (imm (machine-op-immediate op))
         ;; Three-operand forms read both inputs before writing the result,
         ;; so the result may share a register with either dying input.
         (result (if (ppc64le-assigned-register dst) dst '(:reg 3)))
         (r (ppc64le-assigned-register result)))
    (flet ((move (to from) (encode-assigned-move-ppc64le c homes load store to from)))
      (when (eq (first dst) :immediate)
        (assert (and (eq code :literal) (= imm (second dst))))
        (return-from encode-assigned-operation-ppc64le))
      (when (eq code :vector-read)
        (let ((owner (or (and *direct-operands* (ppc64le-assigned-register lhs)) 3))
              (index (or (and *direct-operands* (ppc64le-assigned-register rhs)) 12))
              (out (or (and *direct-operands* (ppc64le-assigned-register dst)) 3)))
          (move (list :reg owner) lhs)
          (move (list :reg index) rhs)
          (ppc64le-vector-read c owner index out)
          (return-from encode-assigned-operation-ppc64le (move dst (list :reg out)))))
      (when (eq code :copy)
        (return-from encode-assigned-operation-ppc64le (move dst lhs)))
      (if (eq code :literal)
          (egcl.abi::ppc-load-tagged c r imm)
          (let ((left (or (ppc64le-assigned-register lhs) (progn (move '(:reg 3) lhs) 3))))
            (assert (null (machine-op-tie op)))
            (cond (imm (ppc64le-arithmetic-immediate c code r left imm))
                  ((ppc64le-assigned-register rhs)
                   (egcl.abi::ppc-arithmetic c code r left (ppc64le-assigned-register rhs)))
                  (t
                   (funcall load 14 (ppc64le-assigned-slot rhs homes))
                   (egcl.abi::ppc-arithmetic c code r left 14)))))
      (move dst result))))

(defun resize-assigned-frame-ppc64le (c homes minimum)
  ;; OSR and recovery both move the raw count before any spill or
  ;; safepoint can touch its former address. r15 is free here.
  (when minimum (egcl.abi::ppc-ld c 15 egcl.abi::+ppc-sp+ 0))
  (egcl.abi::ppc-frame-to-sp c (egcl.abi::ppc-frame-size homes minimum))
  (when minimum (egcl.abi::ppc-std c 15 egcl.abi::+ppc-sp+ 0)))

(defun emit-frame-exit-ppc64le (c homes minimum id phase)
  (incf *frame-exits*)
  (resize-assigned-frame-ppc64le c homes minimum)
  ;; Count the exit and name the exact tagged extent, even when
  ;; alignment hides a word, before resuming the pinned T1 body.
  (egcl.abi::risc-count-deopt c)
  (egcl.abi::ppc-li c 3 homes)
  (egcl.abi::ppc-far-branch c (ecase phase
                                (:before egcl.abi::+exit-before+)
                                (:after-call egcl.abi::+exit-after-call+)
                                (:after-poll egcl.abi::+exit-after-poll+))
                            id))

(defun restore-tagged-homes-ppc64le (c core recipe load store)
  (let ((homes (core-function-homes core)))
    (loop for (dst src) in
          (parallel-moves (loop for (home loc) in (frame-recipe-sources recipe)
                                collect (list (list :slot home) loc)))
          do (encode-assigned-move-ppc64le c homes load store dst src))))

(defun emit-recipe-exit-ppc64le (c core recipe id phase load store)
  (restore-tagged-homes-ppc64le c core recipe load store)
  (emit-frame-exit-ppc64le c (core-function-homes core) (core-function-minimum core) id phase))

(defun encode-guarded-operation-ppc64le (machine op c load store inline-encoder exits)
  (let* ((plan (machine-function-assignment machine))
         (core (cfg-core (machine-function-cfg machine)))
         (key (resume-state-key (instruction-before (machine-op-source op))))
         (recipe (gethash key (assignment-recipes plan)))
         (at (frame-recipe-point recipe))
         (dst (assigned-location plan (first (machine-op-outputs op)) (+ at 2)))
         (result '(:reg 3)) (fail (gensym)) (commit (gensym)))
    (flet ((move (dst src)
             (encode-assigned-move-ppc64le c (core-function-homes core) load store dst src)))
      (destructuring-bind (left right) (machine-op-inputs op)
        (let* ((lhs (assigned-location plan left at)) (rhs (assigned-location plan right at))
               (kind (machine-op-opcode op)))
          (if (eq kind :guard-aref)
              (let ((layout (machine-op-immediate op)))
                (move '(:reg 3) lhs)
                (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ fail)
                (egcl.abi::ppc-layout c 3 egcl.abi::+heap-tag+)
                (egcl.abi::ppc-cmpl-w-imm c 12 layout)
                (egcl.abi::ppc-branch c :ne fail)
                (egcl.abi::risc-check-array-index c (lambda () (move '(:reg 12) rhs)) fail)
                (egcl.abi::risc-array-payload c layout)
                (egcl.abi::risc-array-tag c layout)
                (egcl.abi::ppc-branch c :al commit))
              ;; Register 0 there names the working register, r3. The
              ;; inputs survive, so no overflow edge undoes anything.
              (let* ((out (guard-result-register :ppc64le kind dst lhs rhs recipe))
                     (out (if (eql out 0) 3 out))
                     (a (or (and *direct-operands* (ppc64le-assigned-register lhs)) 3))
                     (b (or (and *direct-operands* (ppc64le-assigned-register rhs)) 12)))
                (setf result (list :reg out))
                (move (list :reg a) lhs)
                (move (list :reg b) rhs)
                (unless (logbitp 0 (machine-op-fixnum-mask op)) (ppc64le-test-fixnum c a fail))
                (unless (logbitp 1 (machine-op-fixnum-mask op)) (ppc64le-test-fixnum c b fail))
                (egcl.abi::ppc-overflow-check c (if (eq kind :guard-add) :add :sub) a b fail)
                (egcl.abi::ppc-mr c out 14)
                (egcl.abi::ppc-branch c :al commit)))))
      (egcl.abi::mark-label c fail)
      (let* ((origins (cfg-origins (machine-function-cfg machine)))
             (id (third key)) (source (and origins (gethash id origins))))
        (cond (inline-encoder (funcall inline-encoder :exit id c load store))
              (source
               ;; Restore this copy's locations before entering the
               ;; original operation's single verified frame exit.
               (restore-tagged-homes-ppc64le c core recipe load store)
               (egcl.abi::ppc-branch c :al (gethash source exits)))
              (t
               (restore-tagged-homes-ppc64le c core recipe load store)
               (when (gethash id exits) (egcl.abi::mark-label c (gethash id exits)))
               (emit-frame-exit-ppc64le c (core-function-homes core) (core-function-minimum core)
                                        id :before))))
      (egcl.abi::mark-label c commit)
      (move dst result))))

(defun ppc64le-entry-checks (c core checks load id inline-encoder)
  ;; The first :before PC owns this exit. All arguments still occupy
  ;; their canonical homes and the body has performed no effects.
  (let ((fail (gensym)) (pass (gensym)))
    (loop for (home . length) in checks do
      (funcall load 3 home)
      (if length
          (progn
            (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ fail)
            (egcl.abi::ppc-layout c 3 egcl.abi::+heap-tag+)
            (egcl.abi::ppc-cmpl-w-imm c 12 egcl.abi::+simple-vector-layout+)
            (egcl.abi::ppc-branch c :ne fail)
            (egcl.abi::ppc-ld c 12 3 (- 8 egcl.abi::+heap-tag+))
            (egcl.abi::ppc-load-constant c 14 (ash length 1))
            (egcl.abi::ppc-cmpld c 12 14)
            (egcl.abi::ppc-branch c :lo fail))
          (ppc64le-test-fixnum c 3 fail)))
    (egcl.abi::ppc-branch c :al pass)
    (egcl.abi::mark-label c fail)
    (if inline-encoder
        (funcall inline-encoder :entry id c load nil)
        (emit-frame-exit-ppc64le c (core-function-homes core) nil id :before))
    (egcl.abi::mark-label c pass)))

(defun encode-ppc64le-leaf (leaf context c homes load store)
  ;; Leaves clobber only r0, r3, r9, r12, r14, r15 and CR0.
  (destructuring-bind (op args bad-list bad-arity bad-number) context
    (let ((inputs (assigned-leaf-inputs leaf)) (dst (assigned-leaf-output leaf)))
      (flet ((input (reg src)
               (encode-assigned-move-ppc64le c homes load store (list :reg reg) src)))
        (when inputs (input 3 (first inputs)))
        (ecase op
          (:nil (egcl.abi::ppc-load-nil c 3))
          ((:symbol :string :literal)
           (let ((r (or (ppc64le-assigned-register dst) 3)))
             (egcl.abi::ppc-root-load c r (ecase op (:symbol 2) (:string 9) (:literal 10))
                                      (second args)))
           (when (ppc64le-assigned-register dst) (return-from encode-ppc64le-leaf)))
          (:character
           (egcl.abi::ppc-load-constant c 3 (logior (ash (second args) 4) egcl.abi::+character-tag+)))
          ((:car :cdr :require-cons)
           (egcl.abi::risc-check-tag c egcl.abi::+list-tag+
                                    (egcl.abi::unary-failure-label c 3 (third args) bad-list))
           (if (eq op :require-cons)
               (progn (egcl.abi::ppc-compare-nil c 3) (egcl.abi::ppc-branch c :eq bad-arity))
               (egcl.abi::ppc-ld c 3 3 (- (if (eq op :car) egcl.abi::+car-offset+
                                              egcl.abi::+cdr-offset+)
                                          egcl.abi::+list-tag+))))
          ((:check-end :branch-nil)
           (egcl.abi::ppc-compare-nil c 3)
           (if (eq op :branch-nil) (egcl.abi::ppc-branch c :eq (second args))
               (egcl.abi::ppc-branch c :ne bad-arity)))
          (:tag-test (egcl.abi::risc-tag-test c (fourth args) (lambda () (input 3 (second inputs)))))
          (:fixnum-test (egcl.abi::risc-fixnum-test c (fourth args) (fifth args)
                                                   (lambda () (input 3 (second inputs)))))
          (:char-code
           (egcl.abi::risc-char-code c (egcl.abi::unary-failure-label c 3 (third args) bad-list)))
          (:code-char
           (egcl.abi::risc-code-char c (egcl.abi::unary-failure-label c 3 (third args) bad-list)))
          ((:single-bits :bits-single) (egcl.abi::risc-single-cast c op bad-list))
          ((:logand :ash-right)
           (input 12 (second inputs))
           (ppc64le-test-fixnum c 3 bad-number)
           (ppc64le-test-fixnum c 12 bad-number)
           (if (eq op :logand)
               (egcl.abi::ppc-and c 3 3 12)
               (progn
                 ;; A negative or oversized count takes the slow path.
                 (egcl.abi::ppc-cmpl-imm c 12 124)
                 (egcl.abi::ppc-branch c :hi bad-number)
                 (egcl.abi::ppc-srdi c 12 12 1)
                 (egcl.abi::ppc-srad c 3 3 12)
                 (egcl.abi::ppc-clrrdi c 3 3 1))))
          ((:complex-real :complex-imag :double-low :double-high)
           (let ((double (member op '(:double-low :double-high))))
             (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ bad-list)
             (egcl.abi::ppc-layout c 3 egcl.abi::+heap-tag+)
             (egcl.abi::ppc-cmpl-w-imm c 12 (if double egcl.abi::+double-layout+
                                                 egcl.abi::+complex-layout+))
             (egcl.abi::ppc-branch c :ne bad-list)
             (if double
                 (progn
                   ;; The binary64 word is little-endian: low half first.
                   (egcl.abi::ppc-lwz c 3 3 (- (if (eq op :double-low) 8 12)
                                               egcl.abi::+heap-tag+))
                   (egcl.abi::ppc-sldi c 3 3 1))
                 (egcl.abi::ppc-ld c 3 3 (- (if (eq op :complex-real) 8 16)
                                            egcl.abi::+heap-tag+))))))
        (when dst (encode-assigned-move-ppc64le c homes load store dst '(:reg 3)))))))

(defun emit-assigned-ppc64le (machine &key force-exit inline-encoder osr-entries)
  (assert (eq :ppc64le (machine-function-target machine)))
  (assert (<= (count-if #'identity (list force-exit inline-encoder)) 1))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (homes (core-function-homes core))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         (schedule (schedule-assignment machine)) (numeric-stubs nil)
         (checks (machine-function-entry-checks machine))
         (exits (make-hash-table))
         (recipe (when force-exit
                   (or (gethash force-exit (assignment-recipes plan))
                       (error "Unknown assigned exit ~S" force-exit))))
         (ops (loop for form in (core-function-operations core)
                    for target = (gethash (first form) (move-schedule-targets schedule))
                    collect (if target (retarget-branch form target) form))))
    (when (or checks (cfg-origins cfg))
      (assert (not (or osr-entries force-exit))))
    ;; Inline misses reconstruct logical frames directly for each copy.
    (when (and (cfg-origins cfg) (not inline-encoder))
      (maphash (lambda (id op)
                 (let ((source (gethash id (cfg-origins cfg))))
                   (when (and source (guarded-operation-p op))
                     (setf (gethash source exits) (gensym)))))
               (machine-function-sites machine)))
    (when (and recipe (eq (fourth force-exit) :before)
               (not (gethash (third force-exit) (machine-function-sites machine))))
      (error "Pre-commit exit needs selected arithmetic"))
    (flet ((encode (op c load store)
             (if (guarded-operation-p op)
                 (encode-guarded-operation-ppc64le machine op c load store inline-encoder exits)
                 (encode-assigned-operation-ppc64le machine op c load store)))
           (shuffle (phase id c load store &optional bad-number)
             (flet ((moves (pairs)
                      (loop for (dst src) in pairs
                            do (encode-assigned-move-ppc64le c homes load store dst src))))
               (when (and recipe (eql id (third force-exit))
                          (eq phase (if (eq (fourth force-exit) :before) :before :after)))
                 ;; Before snapshots follow input splits. After snapshots
                 ;; precede normal edge moves and follow result publication.
                 (when (eq phase :before)
                   (moves (gethash id (move-schedule-before schedule))))
                 (emit-recipe-exit-ppc64le c core recipe id (fourth force-exit) load store)
                 (return-from shuffle t))
               (ecase phase
                 (:leaf
                  (encode-ppc64le-leaf (gethash id (move-schedule-leaves schedule))
                                       bad-number c homes load store))
                 (:numeric
                  (destructuring-bind (kind overflow transfer failure) bad-number
                    (declare (ignore overflow))
                    (let ((leaf (gethash id (move-schedule-leaves schedule))))
                      ;; A tag miss or overflow joins the helper with both
                      ;; inputs intact; it returns a bignum instead of failing.
                      (let ((miss (gensym)) (done (gensym)))
                        (destructuring-bind (lhs rhs) (assigned-leaf-inputs leaf)
                          (moves (list (list '(:reg 3) lhs) (list '(:reg 12) rhs))))
                        (ppc64le-test-fixnum c 3 miss)
                        (ppc64le-test-fixnum c 12 miss)
                        (egcl.abi::ppc-overflow-check c kind 3 12 miss)
                        (egcl.abi::ppc-mr c 3 14)
                        (egcl.abi::mark-label c done)
                        (moves (list (list (assigned-leaf-output leaf) '(:reg 3))))
                        (push (list miss done id kind transfer failure) numeric-stubs)))))
                 (:single
                  (let ((choice (and (assignment-singles plan) (gethash id (assignment-singles plan)))))
                    (when choice
                      (encode-assigned-single-ppc64le machine choice c homes load store bad-number))))
                 (:inline-guard (funcall inline-encoder :guard id c load store) t)
                 ((:prefix :result)
                  (let ((fixed (gethash id (assignment-fixed plan))))
                    (when fixed
                      (moves (if (eq phase :prefix) (fixed-transfer-prefix fixed)
                                 (list (fixed-transfer-result fixed))))
                      t)))
                 (:landing nil)
                 (:entry (unless checks (moves (move-schedule-entry schedule))))
                 (:before
                  (when (and checks (= id (caar ops)))
                    (ppc64le-entry-checks c core checks load id inline-encoder)
                    (moves (move-schedule-entry schedule)))
                  (let ((exit (gethash id exits))
                        (op (gethash id (machine-function-sites machine))))
                    ;; A stronger scalar proof can remove the last guard.
                    (when (and exit (not (and op (guarded-operation-p op))))
                      (let ((skip (gensym)))
                        (egcl.abi::ppc-branch c :al skip)
                        (egcl.abi::mark-label c exit)
                        (emit-frame-exit-ppc64le c homes (core-function-minimum core) id :before)
                        (egcl.abi::mark-label c skip))))
                  (moves (gethash id (move-schedule-before schedule))))
                 ((:distance :compare)
                  (let ((test (gethash id (move-schedule-comparisons schedule))))
                    (when test
                      (let* ((left (assigned-comparison-left test))
                             (right (assigned-comparison-right test))
                             (a (or (ppc64le-assigned-register left) 12))
                             (b (or (and (eq phase :compare) (ppc64le-assigned-register right)) 3)))
                        (moves (list (list (list :reg a) left) (list (list :reg b) right)))
                        (when bad-number
                          (loop for r in (list a b) for bit from 0
                                unless (logbitp bit (assigned-comparison-fixnum-mask test))
                                  do (ppc64le-test-fixnum c r bad-number)))
                        (if (eq phase :distance)
                            ;; Unsigned, as the group branches expect.
                            (progn (egcl.abi::ppc-subf c b a b)
                                   (egcl.abi::ppc-cmpl-imm c b 8))
                            (egcl.abi::ppc-cmpd c a b)))
                      t)))
                 (:save-poll
                  ;; Only register-to-slot stores before the helper call.
                  (moves (gethash id (move-schedule-poll-saves schedule))))
                 (:after-poll
                  (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
                        do (encode-assigned-move-ppc64le c homes load store reg slot)))
                 (:after (moves (gethash id (move-schedule-after schedule))))
                 (:stubs
                  (loop for (miss done site kind transfer failure) in numeric-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; r3 and r12 still hold both original operands.
                    (egcl.abi::mark-label c miss)
                    (moves saves)
                    ;; Noncollecting arithmetic(exec, lhs, rhs, op). The
                    ;; host helper clobbers its inputs, so a failure edge
                    ;; keeps them above the link area of a 48-byte slice.
                    (when failure
                      (egcl.abi::ppc-sp-adjust c -48)
                      (egcl.abi::ppc-std c 3 egcl.abi::+ppc-sp+ 32)
                      (egcl.abi::ppc-std c 12 egcl.abi::+ppc-sp+ 40))
                    (egcl.abi::ppc-mr c 5 12)
                    (egcl.abi::ppc-mr c 4 3)
                    (egcl.abi::ppc-mr c 3 egcl.abi::+ppc-exec+)
                    (egcl.abi::ppc-li c 6 (if (eq kind :add) 0 1))
                    (egcl.abi::ppc-call-helper c egcl.abi::+exec-arithmetic+)
                    (if failure
                        (let ((ok (gensym)))
                          (egcl.abi::ppc-ld c 14 egcl.abi::+ppc-exec+ egcl.abi::+exec-pending+)
                          (egcl.abi::ppc-cbz c 14 ok)
                          (egcl.abi::ppc-ld c 3 egcl.abi::+ppc-sp+ 32)
                          (egcl.abi::ppc-ld c 4 egcl.abi::+ppc-sp+ 40)
                          (egcl.abi::ppc-sp-adjust c 48)
                          (egcl.abi::ppc-branch c :al failure)
                          (egcl.abi::mark-label c ok)
                          (egcl.abi::ppc-sp-adjust c 48))
                        (egcl.abi::risc-pending c transfer))
                    (loop for (slot reg) in saves
                          do (encode-assigned-move-ppc64le c homes load store reg slot))
                    (egcl.abi::ppc-branch c :al done))
                  (when inline-encoder (funcall inline-encoder :stubs nil c load store))
                  (when osr-entries (funcall osr-entries c load store))
                  (loop for (label pairs target) in (move-schedule-stubs schedule) do
                    (egcl.abi::mark-label c label)
                    (moves pairs)
                    (egcl.abi::ppc-branch c :al target)))))))
      (egcl.abi::emit-baseline
       (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
       (+ homes (assignment-spill-count plan)) ops
       (core-function-minimum core) (core-function-rest-p core)
       (machine-function-sites machine) #'encode nil #'shuffle (move-schedule-leaves schedule)))))
