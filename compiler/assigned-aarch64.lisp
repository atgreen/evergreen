;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bridge the assigned graph to the EGC1 AArch64 object and map writer.
;;; Load after assign.lisp and template-arm64.lisp. This mirrors
;;; assigned-s390x.lisp: X0 is the reserved working register like R2
;;; and X9 the cycle and index scratch like R8. X16 and X17 sit outside
;;; the register bank; X16 holds a second operand loaded from a slot
;;; and X17 addresses far homes. Template operations still see
;;; canonical homes. Values stay in registers only across selected
;;; operations and the moves between them.
(in-package #:egcl.xc)

(defun aarch64-assigned-register (loc)
  (case (first loc) (:reg (second loc)) (:scratch 9)))

(defun aarch64-assigned-slot (loc homes)
  (ecase (first loc) (:slot (second loc)) (:spill (+ homes (second loc)))))

(defun encode-assigned-move-aarch64 (c homes load store dst src)
  ;; X9 may be holding the saved side of a parallel copy cycle. Use the
  ;; separately reserved X0 for a memory-to-memory copy.
  (unless (equal dst src)
    (let ((d (aarch64-assigned-register dst)) (s (aarch64-assigned-register src)))
      (cond ((eq (first src) :immediate)
             (let ((r (or d 0)))
               ;; Immediate sources are mathematical; add the tag here.
               (egcl.abi::a64-load-tagged c r (second src))
               (unless d (funcall store (aarch64-assigned-slot dst homes) r))))
            ((and d s) (egcl.abi::a64-mov c d s))
            (d (funcall load d (aarch64-assigned-slot src homes)))
            (t (unless s (funcall load 0 (aarch64-assigned-slot src homes)))
               (funcall store (aarch64-assigned-slot dst homes) (or s 0)))))))

(defun encode-assigned-single-aarch64 (machine choice c homes load store bad-number)
  ;; Unboxed singles live in S2-S31. A tagged single keeps its bits in
  ;; the high word and the immediate tag in the entire low word.
  (multiple-value-bind (inputs dst) (single-locations machine choice)
    (let* ((op (instruction-op (machine-op-source (single-placement-op choice))))
           (output (single-placement-result choice))
           (r (or output 0)))
      (flet ((input (i)
               (let ((reg (nth i (single-placement-inputs choice))))
                 (when (logbitp i (single-placement-loads choice))
                   (encode-assigned-move-aarch64 c homes load store '(:reg 0) (nth i inputs))
                   (egcl.abi::a64-cmp-w-imm c 0 egcl.abi::+single-tag+)
                   (egcl.abi::a64-branch c :ne bad-number)
                   (egcl.abi::a64-lsr c 16 0 32)
                   (egcl.abi::a64 c (logior #x1e270200 reg)))       ; FMOV Sreg,W16
                 reg)))
        (let ((a (input 0)) (b (input 1)) (number (gensym)))
          (egcl.abi::a64 c (logior (ecase op (:single-add #x1e202800) (:single-mul #x1e200800))
                                   (ash b 16) (ash a 5) r))
          ;; Only further ADD/MUL operations consume the raw register.
          ;; Canonicalize each tagged result, including recovery copies.
          (egcl.abi::a64 c (logior #x1e260010 (ash r 5)))           ; FMOV W16,Sr
          (egcl.abi::a64 c (logior #x1e202000 (ash r 16) (ash r 5))) ; FCMP Sr,Sr
          (egcl.abi::a64-branch c :vc number)
          (egcl.abi::a64-movz c 16 #x7fc0 1)
          (egcl.abi::mark-label c number)
          (egcl.abi::a64-lsl c 0 16 32)
          (egcl.abi::a64-movk c 0 egcl.abi::+single-tag+ 0)
          (encode-assigned-move-aarch64 c homes load store dst '(:reg 0))
          t)))))

(defun aarch64-vector-read (c owner index result)
  ;; LDR result,[owner+16-tag, index*4] with the tagged index scaled in X9.
  (egcl.abi::a64-lsl c 9 index 2)
  (egcl.abi::a64-add-imm c 16 owner (- 16 egcl.abi::+heap-tag+))
  (egcl.abi::a64-load-indexed c 3 result 16 9))

(defun aarch64-test-fixnum (c reg failure)
  (egcl.abi::a64-tst-imm c reg 1)
  (egcl.abi::a64-branch c :ne failure))

(defun aarch64-arithmetic-immediate (c op r n imm)
  ;; R = N op IMM. ADD and SUB take a 12-bit immediate, optionally shifted
  ;; by 12, and AND takes a logical immediate. Other values use X16.
  (let ((addend (if (eq op :sub) (- imm) imm)))
    (cond ((and (member op '(:add :sub)) (egcl.abi::a64-add-immediate-p addend))
           (egcl.abi::a64-add-imm c r n addend))
          ((and (eq op :logand) (egcl.abi::a64-logical-immediate imm))
           (egcl.abi::a64-and-bits c r n imm))
          (t (egcl.abi::a64-load-constant c 16 (ldb (byte 64 0) imm))
             (egcl.abi::a64-arithmetic c op r n 16)))))

(defun encode-assigned-operation-aarch64 (machine op c load store)
  ;; Pruning keeps a dead site for recovery but removes its operands.
  (when (eq (machine-op-opcode op) :dead)
    (return-from encode-assigned-operation-aarch64))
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
         (result (if (aarch64-assigned-register dst) dst '(:reg 0)))
         (r (aarch64-assigned-register result)))
    (flet ((move (to from) (encode-assigned-move-aarch64 c homes load store to from)))
      (when (eq (first dst) :immediate)
        (assert (and (eq code :literal) (= imm (second dst))))
        (return-from encode-assigned-operation-aarch64))
      (when (eq code :vector-read)
        (let ((owner (or (and *direct-operands* (aarch64-assigned-register lhs)) 0))
              (index (or (and *direct-operands* (aarch64-assigned-register rhs)) 9))
              (out (or (and *direct-operands* (aarch64-assigned-register dst)) 0)))
          (move (list :reg owner) lhs)
          (move (list :reg index) rhs)
          (aarch64-vector-read c owner index out)
          (return-from encode-assigned-operation-aarch64 (move dst (list :reg out)))))
      (when (eq code :copy)
        (return-from encode-assigned-operation-aarch64 (move dst lhs)))
      (if (eq code :literal)
          (egcl.abi::a64-load-tagged c r imm)
          (let ((left (or (aarch64-assigned-register lhs) (progn (move '(:reg 0) lhs) 0))))
            (assert (null (machine-op-tie op)))
            (cond (imm (aarch64-arithmetic-immediate c code r left imm))
                  ((aarch64-assigned-register rhs)
                   (egcl.abi::a64-arithmetic c code r left (aarch64-assigned-register rhs)))
                  (t
                   (funcall load 16 (aarch64-assigned-slot rhs homes))
                   (egcl.abi::a64-arithmetic c code r left 16)))))
      (move dst result))))

(defun resize-assigned-frame-aarch64 (c homes minimum)
  ;; OSR and recovery both move the raw count before any spill or
  ;; safepoint can touch its former address. X17 is free here.
  (when minimum (egcl.abi::a64-ldr c 17 egcl.abi::+a64-sp+ 0))
  (egcl.abi::a64-frame-to-sp c (egcl.abi::entry-frame-size homes minimum))
  (when minimum (egcl.abi::a64-str c 17 egcl.abi::+a64-sp+ 0)))

(defun emit-frame-exit-aarch64 (c homes minimum id phase)
  (incf *frame-exits*)
  (resize-assigned-frame-aarch64 c homes minimum)
  ;; Count the exit and name the exact tagged extent, even when
  ;; alignment hides a word, before resuming the pinned T1 body.
  (egcl.abi::risc-count-deopt c)
  (egcl.abi::a64-movz c 0 homes)
  (egcl.abi::a64-far-branch c (ecase phase
                          (:before egcl.abi::+exit-before+)
                          (:after-call egcl.abi::+exit-after-call+)
                          (:after-poll egcl.abi::+exit-after-poll+))
                      id))

(defun restore-tagged-homes-aarch64 (c core recipe load store)
  (let ((homes (core-function-homes core)))
    (loop for (dst src) in
          (parallel-moves (loop for (home loc) in (frame-recipe-sources recipe)
                                collect (list (list :slot home) loc)))
          do (encode-assigned-move-aarch64 c homes load store dst src))))

(defun emit-recipe-exit-aarch64 (c core recipe id phase load store)
  (restore-tagged-homes-aarch64 c core recipe load store)
  (emit-frame-exit-aarch64 c (core-function-homes core) (core-function-minimum core) id phase))

(defun aarch64-field-checks (machine)
  ;; A straight-line group of stores may check the receiver once. Follow
  ;; SSA copies only. Each store still needs its own binding, value and
  ;; old-tag guards, and its own Before exit for a partially updated object.
  ;; Checked calls end their own basic blocks. Follow Core order and
  ;; discard the proof at every label, branch or intervening effect.
  (let ((checks (make-hash-table)) (sites (machine-function-sites machine))
        head receiver layout)
    (dolist (form (core-function-operations (cfg-core (machine-function-cfg machine))))
      (let ((op (gethash (first form) sites)))
        (cond ((eq (second form) :copy))
              ((and op (eq (machine-op-opcode op) :guard-field))
               (let* ((desc (second (machine-op-immediate op)))
                      (owner (and (eq :write (first desc))
                                  (copy-source (second (machine-op-inputs op)))))
                      (id (caar (third desc))) (size (+ 2 (second desc))))
                 (cond ((null owner) (setf head nil))
                       ((and head (eq owner receiver) (eql layout id))
                        (setf (gethash head checks) (max size (gethash head checks))
                              (gethash op checks) :checked))
                       (t (setf head op receiver owner layout id
                                (gethash op checks) size)))))
              (t (setf head nil)))))
    checks))

(defun aarch64-guard-field (c descriptor lhs rhs move fail check)
  ;; Only scratch registers change until every guard has passed. The
  ;; original CALL must still be able to run with its exact T1 inputs.
  (destructuring-bind (slot (kind index ((layout bounds)))) descriptor
    (let ((writer (eq kind :write))
          (offset (- (* (1+ index) egcl.abi::+word+) egcl.abi::+instance-tag+)))
      (egcl.abi::a64-guard-binding c slot 0 fail)
      (when writer
        (funcall move '(:reg 0) lhs)
        (if bounds
            (egcl.abi::risc-fixnum-guard c (first bounds) (second bounds) fail)
            (aarch64-test-fixnum c 0 fail)))
      (funcall move '(:reg 0) (if writer rhs lhs))
      (unless (eq check :checked)
        (egcl.abi::risc-check-tag c egcl.abi::+instance-tag+ fail)
        (egcl.abi::a64-layout c 0 egcl.abi::+instance-tag+)
        (egcl.abi::a64-cmp-w-imm c 9 layout)
        (egcl.abi::a64-branch c :ne fail)
        (egcl.abi::a64-ldr-w c 9 0 (- 4 egcl.abi::+instance-tag+))
        (egcl.abi::a64-cmp-w-imm c 9 (or check (+ 2 index)))
        (egcl.abi::a64-branch c :lt fail))
      (if writer
          (progn
            ;; A raw store is safe only between two immediate values.
            (egcl.abi::a64-ldr c 9 0 offset)
            (egcl.abi::a64-tst-imm c 9 egcl.abi::+fixnum-mask+)
            (egcl.abi::a64-branch c :ne fail)
            (funcall move '(:reg 9) lhs)
            (egcl.abi::a64-str c 9 0 offset)
            (egcl.abi::a64-mov c 0 9))
          (progn
            (egcl.abi::a64-ldr c 0 0 offset)
            (when bounds
              (assert (zerop (first bounds)))
              (egcl.abi::risc-fixnum-guard c 0 (second bounds) fail)))))))

(defun encode-guarded-operation-aarch64 (machine op c load store inline-encoder exits helper field-checks)
  (let* ((plan (machine-function-assignment machine))
         (core (cfg-core (machine-function-cfg machine)))
         (key (resume-state-key (instruction-before (machine-op-source op))))
         (recipe (gethash key (assignment-recipes plan)))
         (at (frame-recipe-point recipe))
         (dst (and (machine-op-outputs op)
                   (assigned-location plan (first (machine-op-outputs op)) (+ at 2))))
         (result '(:reg 0)) (fail (gensym)) (commit (gensym)))
    (flet ((move (dst src)
             (encode-assigned-move-aarch64 c (core-function-homes core) load store dst src)))
      (destructuring-bind (left &optional right value) (machine-op-inputs op)
        (let* ((lhs (assigned-location plan left at))
               (rhs (and right (assigned-location plan right at)))
               (kind (machine-op-opcode op)))
          (case kind
            (:guard-product
             ;; Leave every assigned input intact until both checks pass.
             ;; A miss resumes before the multiply, after earlier stores.
             (move '(:reg 0) lhs)
             (unless (logbitp 0 (machine-op-fixnum-mask op))
               (aarch64-test-fixnum c 0 fail))
             (egcl.abi::a64-load-constant c 9 (machine-op-immediate op))
             (egcl.abi::a64-checked-product c 9 fail)
             (egcl.abi::a64-branch c :al commit))
            (:guard-field
             (aarch64-guard-field c (machine-op-immediate op) lhs rhs #'move fail
                                   (and field-checks (gethash op field-checks)))
             (egcl.abi::a64-branch c :al commit))
            ((:guard-aref :guard-octet-store :guard-u16-store)
              (let ((layout (machine-op-immediate op)) (wide (eq kind :guard-u16-store)))
                ;; Preserve all assigned inputs until the final check.
                ;; A miss replays the original store, including its errors.
                (when value
                  (move '(:reg 0) (assigned-location plan value at))
                  (egcl.abi::risc-fixnum-guard c 0 (if wide 65535 255) fail)
                  (egcl.abi::a64-mov c 6 0))
                (move '(:reg 0) lhs)
                (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ fail)
                (egcl.abi::a64-layout c 0 egcl.abi::+heap-tag+)
                (egcl.abi::a64-cmp-w-imm c 9 layout)
                (egcl.abi::a64-branch c :ne fail)
                (egcl.abi::risc-check-array-index c (lambda () (move '(:reg 9) rhs)) fail)
                (if value
                    (progn
                      ;; Packed lanes contain no GC edges. A tagged index
                      ;; is already a byte displacement for a halfword.
                      (unless wide (egcl.abi::a64-lsr c 9 9 1))
                      (egcl.abi::a64-add-imm c 0 0 (- 16 egcl.abi::+heap-tag+))
                      (egcl.abi::a64-lsr c 16 6 1)
                      (egcl.abi::a64-store-indexed c (if wide 1 0) 16 0 9)
                      (egcl.abi::a64-mov c 0 6))
                    (progn
                      (egcl.abi::risc-array-payload c layout)
                      (egcl.abi::risc-array-tag c layout)))
                (egcl.abi::a64-branch c :al commit)))
            (otherwise
              (let* ((imm (machine-op-immediate op))
                     (delta (and imm (* imm (if (eq kind :guard-add) 2 -2)))))
                (multiple-value-bind (out undo) (guard-result-register :aarch64 kind dst lhs rhs recipe)
                  (let ((a (or (and *direct-operands* (aarch64-assigned-register lhs)) 0))
                        (b (or (and *direct-operands* (aarch64-assigned-register rhs)) 9)))
                    (setf result (list :reg out))
                    (move (list :reg a) lhs)
                    (unless (logbitp 0 (machine-op-fixnum-mask op)) (aarch64-test-fixnum c a fail))
                    (cond ((and delta (egcl.abi::a64-add-immediate-p delta))
                           (egcl.abi::a64-add-imm c out a delta t))
                          (delta
                           (egcl.abi::a64-load-constant c b delta)
                           (egcl.abi::a64-adds c out a b))
                          (t
                           (move (list :reg b) rhs)
                           (unless (logbitp 1 (machine-op-fixnum-mask op)) (aarch64-test-fixnum c b fail))
                           (if (eq kind :guard-add)
                               (egcl.abi::a64-adds c out a b)
                               (egcl.abi::a64-subs c out a b))))
                    (egcl.abi::a64-branch c :vc commit)
                    ;; On overflow, restore any input overwritten by OUT.
                    (ecase undo
                      ((nil))
                      (:left
                       (cond (delta (aarch64-arithmetic-immediate c :sub out out delta))
                             ((eq kind :guard-add) (egcl.abi::a64-sub c out out b))
                             (t (egcl.abi::a64-add c out out b))))
                      (:right (if (eq kind :guard-add)
                                  (egcl.abi::a64-sub c out out a)
                                  (egcl.abi::a64-sub c out a out)))))))))))
      (egcl.abi::mark-label c fail)
      (let* ((origins (cfg-origins (machine-function-cfg machine)))
             (id (third key)) (source (and origins (gethash id origins))))
        (cond (inline-encoder (funcall inline-encoder :exit id c load store))
              (source
               ;; Restore this copy's locations before entering the
               ;; original operation's single verified frame exit.
               (restore-tagged-homes-aarch64 c core recipe load store)
               (egcl.abi::a64-branch c :al (gethash source exits)))
              (t
               (restore-tagged-homes-aarch64 c core recipe load store)
               (when (gethash id exits) (egcl.abi::mark-label c (gethash id exits)))
               ;; After restoring the canonical homes, report the failed
               ;; assumption to the helper arena. INSTALL is noncollecting
               ;; and uses the PC to identify this version of the body.
               (when helper
                 (egcl.abi::a64-mov c 0 egcl.abi::+a64-exec+)
                 (egcl.abi::a64-movz c 1 egcl.abi::+install-helper-miss+)
                 (egcl.abi::a64 c #x10000002) ; ADR X2, .
                 ;; INSTALL_HELPER_MISS filters the failed layout alone
                 ;; on retry. The high word identifies the assumption.
                 (let* ((layout (and (member (machine-op-opcode op)
                                             '(:guard-aref :guard-octet-store :guard-u16-store))
                                     (machine-op-immediate op)))
                        (assumption (cond ((eq (machine-op-opcode op) :guard-field) 3)
                                          ((eql layout egcl.abi::+simple-vector-layout+) 2)
                                          ((eql layout egcl.abi::+u16-vector-layout+) 4)
                                          ((eql layout egcl.abi::+string-layout+) 5)
                                          (t 0))))
                   (egcl.abi::a64-load-constant c 3 (logior id (ash assumption 32))))
                 (egcl.abi::a64-call-helper c egcl.abi::+exec-install-code+))
               (emit-frame-exit-aarch64 c (core-function-homes core) (core-function-minimum core)
                                        id :before))))
      (egcl.abi::mark-label c commit)
      (when dst (move dst result)))))

(defun aarch64-entry-checks (c core checks load id inline-encoder)
  ;; The first :before PC owns this exit. All arguments still occupy
  ;; their canonical homes and the body has performed no effects.
  (let ((fail (gensym)) (pass (gensym)))
    (loop for (home . length) in checks do
      (funcall load 0 home)
      (if length
          (progn
            (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ fail)
            (egcl.abi::a64-layout c 0 egcl.abi::+heap-tag+)
            (egcl.abi::a64-cmp-w-imm c 9 egcl.abi::+simple-vector-layout+)
            (egcl.abi::a64-branch c :ne fail)
            (egcl.abi::a64-ldr c 9 0 (- 8 egcl.abi::+heap-tag+))
            (egcl.abi::a64-load-constant c 16 (ash length 1))
            (egcl.abi::a64-cmp c 9 16)
            (egcl.abi::a64-branch c :lo fail))
          (aarch64-test-fixnum c 0 fail)))
    (egcl.abi::a64-branch c :al pass)
    (egcl.abi::mark-label c fail)
    (if inline-encoder
        (funcall inline-encoder :entry id c load nil)
        (emit-frame-exit-aarch64 c (core-function-homes core) nil id :before))
    (egcl.abi::mark-label c pass)))

(defun encode-aarch64-leaf (leaf context c homes load store)
  ;; Leaves clobber only X0, X6, X9, X16, X17 and the flags.
  (destructuring-bind (op args bad-list bad-arity bad-number) context
    (let ((inputs (assigned-leaf-inputs leaf)) (dst (assigned-leaf-output leaf)))
      (flet ((input (reg src)
               (encode-assigned-move-aarch64 c homes load store (list :reg reg) src)))
        (when inputs (input 0 (first inputs)))
        (ecase op
          (:nil (egcl.abi::a64-load-nil c 0))
          ((:symbol :string :literal)
           (let ((r (or (aarch64-assigned-register dst) 0)))
             (egcl.abi::a64-root-load c r (ecase op (:symbol 2) (:string 9) (:literal 10))
                                      (second args)))
           (when (aarch64-assigned-register dst) (return-from encode-aarch64-leaf)))
          (:character
           (egcl.abi::a64-load-constant c 0 (logior (ash (second args) 4) egcl.abi::+character-tag+)))
          ((:car :cdr :require-cons)
           (egcl.abi::risc-check-tag c egcl.abi::+list-tag+
                                    (egcl.abi::unary-failure-label c 0 (third args) bad-list))
           (if (eq op :require-cons)
               (progn (egcl.abi::a64-compare-nil c 0) (egcl.abi::a64-branch c :eq bad-arity))
               (egcl.abi::a64-ldr c 0 0 (- (if (eq op :car) egcl.abi::+car-offset+
                                               egcl.abi::+cdr-offset+)
                                           egcl.abi::+list-tag+))))
          ((:check-end :branch-nil)
           (egcl.abi::a64-compare-nil c 0)
           (if (eq op :branch-nil) (egcl.abi::a64-branch c :eq (second args))
               (egcl.abi::a64-branch c :ne bad-arity)))
          (:tag-test (egcl.abi::risc-tag-test c (fourth args) (lambda () (input 0 (second inputs)))))
          (:fixnum-test (egcl.abi::risc-fixnum-test c (fourth args) (fifth args)
                                                   (lambda () (input 0 (second inputs)))))
          (:char-code
           (egcl.abi::risc-char-code c (egcl.abi::unary-failure-label c 0 (third args) bad-list)))
          (:code-char
           (egcl.abi::risc-code-char c (egcl.abi::unary-failure-label c 0 (third args) bad-list)))
          ((:single-bits :bits-single) (egcl.abi::risc-single-cast c op bad-list))
          (:try-ash
           (input 9 (second inputs))
           (egcl.abi::a64-try-ash c (assigned-leaf-interval-proof leaf)))
          ((:logand :ash-right)
           (input 9 (second inputs))
           (aarch64-test-fixnum c 0 bad-number)
           (aarch64-test-fixnum c 9 bad-number)
           (if (eq op :logand)
               (egcl.abi::a64-and c 0 0 9)
               (progn
                 (egcl.abi::a64-cmp-imm c 9 124)
                 (egcl.abi::a64-branch c :hi bad-number)
                 (egcl.abi::a64-lsr c 9 9 1)
                 (egcl.abi::a64-asrv c 0 0 9)
                 (egcl.abi::a64-and-imm c 0 0 :not-1))))
          ((:complex-real :complex-imag :double-low :double-high)
           (let ((double (member op '(:double-low :double-high))))
             (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ bad-list)
             (egcl.abi::a64-layout c 0 egcl.abi::+heap-tag+)
             (egcl.abi::a64-cmp-w-imm c 9 (if double egcl.abi::+double-layout+
                                               egcl.abi::+complex-layout+))
             (egcl.abi::a64-branch c :ne bad-list)
             (if double
                 (progn
                   ;; The binary64 word is little-endian: low half first.
                   (egcl.abi::a64-ldr-w c 0 0 (- (if (eq op :double-low) 8 12)
                                                 egcl.abi::+heap-tag+))
                   (egcl.abi::a64-lsl c 0 0 1))
                 (egcl.abi::a64-ldr c 0 0 (- (if (eq op :complex-real) 8 16)
                                             egcl.abi::+heap-tag+))))))
        (when dst (encode-assigned-move-aarch64 c homes load store dst '(:reg 0)))))))

(defun aarch64-widen-bias (tree)
  ;; Accept one byte and one code point per trip. A high-bit test may
  ;; add a power of two. Even the largest result must precede surrogates.
  (flet ((value (leaf)
           (when (and (eq (first leaf) :advance) (eql (second leaf) 1)
                      (eql (third leaf) 1) (= (length (fourth leaf)) 1))
             (let ((write (first (fourth leaf))))
               (when (and (eql (first write) 0) (consp (second write)))
                 (scan-expr (second write)))))))
    (cond ((equal (value tree) '(:byte 0)) 0)
          ((and (eq (first tree) :split) (equal (second tree) '(:byte 0))
                (eql (third tree) 128) (equal (value (fourth tree)) '(:byte 0)))
           (let ((high (value (fifth tree))))
             (when (and (consp high) (eq (first high) :add)
                        (equal (second high) '(:byte 0))
                        (typep (third high) '(integer 1 32768))
                        (= (logcount (third high)) 1))
               (third high)))))))

(defun aarch64-widen-loop (machine schedule region)
  (let* ((scan (assigned-scan-loop machine schedule region #'identity))
         (roles (third scan)))
    (when (and (= (length roles) 7)
               (eq (cdr (assoc :read-kind roles)) :aref)
               (eq (cdr (assoc :write-kind roles)) :schar-store)
               (loop for key in '(:src :dst :end :i :j)
                     always (member (second (assoc key roles)) '(:reg :slot :spill))))
      (let ((bias (aarch64-widen-bias (second scan))))
        (when bias (list (first scan) roles bias))))))

(defun emit-aarch64-widen (c scan homes load store)
  ;; Use only reserved registers and V0/V1. Derived pointers die before
  ;; the original poll, which can save the updated cursors and move roots.
  (assert (not (intersection '(0 6 8 9 16 17) (register-bank :aarch64))))
  (let ((scalar (gensym)) (again (gensym)) (done (gensym))
        (roles (second scan)) (bias (third scan)))
    (flet ((fetch (reg key)
             (encode-assigned-move-aarch64 c homes load store (list :reg reg)
                                           (cdr (assoc key roles))))
           (publish (reg key)
             (encode-assigned-move-aarch64 c homes load store (cdr (assoc key roles))
                                           (list :reg reg)))
           (layout (kind)
             (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ scalar)
             (egcl.abi::a64-layout c 0 egcl.abi::+heap-tag+)
             (egcl.abi::a64-cmp-w-imm c 9 kind)
             (egcl.abi::a64-branch c :ne scalar)))
      (fetch 0 :dst)
      (layout egcl.abi::+string-layout+)
      (egcl.abi::a64-ldr-w c 9 0 (- 4 egcl.abi::+heap-tag+))
      (egcl.abi::a64-lsr c 9 9 (1- (integer-length egcl.abi::+literal-string-size+)))
      (egcl.abi::a64-cbnz c 9 scalar)
      (egcl.abi::a64-mov c 6 0)
      (fetch 0 :src)
      (layout egcl.abi::+octet-vector-layout+)
      (fetch 8 :j)
      (fetch 9 :end)
      ;; X7 can hold a live tagged value here. Use X17 only between
      ;; home accesses, which may need it to address a distant slot.
      (fetch 17 :i)
      (dolist (reg '(17 8 9))
        (aarch64-test-fixnum c reg scalar)
        (egcl.abi::a64-lsr c 16 reg 31)
        (egcl.abi::a64-cbnz c 16 scalar))
      (egcl.abi::a64-ldr c 16 0 (- 8 egcl.abi::+heap-tag+))
      (egcl.abi::a64-cmp c 9 16)
      (egcl.abi::a64-branch c :hi scalar)
      (egcl.abi::a64-subs c 9 9 17)
      (egcl.abi::a64-branch c :lo scalar)
      (egcl.abi::a64-ldr c 16 6 (- 8 egcl.abi::+heap-tag+))
      (egcl.abi::a64-subs c 16 16 8)
      (egcl.abi::a64-branch c :lo scalar)
      (egcl.abi::a64-cmp c 9 16)
      (egcl.abi::a64 c #x9a909129) ; CSEL X9,X9,X16,LS
      (egcl.abi::a64-add-imm c 0 0 (- 16 egcl.abi::+heap-tag+))
      (egcl.abi::a64-lsr c 16 17 1)
      (egcl.abi::a64-add c 0 0 16)
      (egcl.abi::a64-add-imm c 6 6 (- 16 egcl.abi::+heap-tag+))
      (egcl.abi::a64-lsl c 16 8 1)
      (egcl.abi::a64-add c 6 6 16)
      (egcl.abi::mark-label c again)
      ;; Even lane 7 must meet SCAN-INTERIOR's 16-element lookahead.
      (egcl.abi::a64-cmp-imm c 9 (* 2 (+ 16 7)))
      (egcl.abi::a64-branch c :lo done)
      (egcl.abi::a64-ldrb c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-poll-requested+)
      (egcl.abi::a64-cbnz c 16 done)
      (egcl.abi::a64 c #xfc408400) ; LDR D0,[X0],#8
      (egcl.abi::a64 c #x2f08a400) ; USHLL V0.8H,V0.8B,#0
      (when (plusp bias)
        (egcl.abi::a64 c #x6f190401) ; USHR V1.8H,V0.8H,#7
        (egcl.abi::a64 c (logior #x4f105421 (ash (1- (integer-length bias)) 16))) ; SHL V1.8H,V1.8H,#K
        (egcl.abi::a64 c #x4e618400)) ; ADD V0.8H,V0.8H,V1.8H
      (egcl.abi::a64 c #x6f10a401) ; USHLL2 V1.4S,V0.8H,#0
      (egcl.abi::a64 c #x2f10a400) ; USHLL V0.4S,V0.4H,#0
      (egcl.abi::a64 c #xac8104c0) ; STP Q0,Q1,[X6],#32
      (egcl.abi::a64-add-imm c 17 17 16)
      (egcl.abi::a64-add-imm c 8 8 16)
      (egcl.abi::a64-add-imm c 9 9 -16)
      (egcl.abi::a64-branch c :al again)
      (egcl.abi::mark-label c done)
      (egcl.abi::a64-mov c 16 17)
      (publish 16 :i)
      (publish 8 :j)
      (egcl.abi::mark-label c scalar))))

(defun aarch64-octet-entry (c load vec miss)
  (egcl.abi::a64-ldrb c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-poll-requested+)
  (egcl.abi::a64-cbnz c 16 miss)
  (funcall load 0 vec)
  (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ miss)
  (egcl.abi::a64-layout c 0 egcl.abi::+heap-tag+)
  (egcl.abi::a64-cmp-w-imm c 9 egcl.abi::+octet-vector-layout+)
  (egcl.abi::a64-branch c :ne miss))

(defun aarch64-bounded-argument (c load r home bound miss)
  (funcall load r home)
  (aarch64-test-fixnum c r miss)
  (egcl.abi::a64-load-constant c 16 (* 2 bound))
  (egcl.abi::a64-cmp c r 16)
  (egcl.abi::a64-branch c :hi miss))

(defun emit-aarch64-octet-scan (c scan load)
  ;; After the prologue the original arguments are still in their homes.
  ;; No writes or calls before a miss. The proof caps this at 512 bytes.
  (destructuring-bind (vec x y end mask limit) scan
    (let ((miss (gensym)) (step (gensym)) (done (gensym)))
      (aarch64-octet-entry c load vec miss)
      (egcl.abi::a64-ldr c 9 0 (- 8 egcl.abi::+heap-tag+))
      (egcl.abi::a64-load-constant c 16 (* 2 (1+ mask)))
      (egcl.abi::a64-cmp c 9 16)
      (egcl.abi::a64-branch c :lo miss)
      (flet ((index (r home bound)
               (aarch64-bounded-argument c load r home bound miss)
               (egcl.abi::a64-lsr c r r 1)))
        (index 6 end mask)
        ;; Neither index may wrap, including the scalar read at LIMIT.
        (let ((bound (- mask (* 16 (ceiling limit 16)))))
          (index 7 x bound)
          (index 8 y bound)))
      ;; A stop behind X cannot be reached before LIMIT without wrap.
      (egcl.abi::a64-sub c 6 6 7)
      (egcl.abi::a64-movz c 16 limit)
      (egcl.abi::a64-cmp c 6 16)
      (egcl.abi::a64 c #x9a9090c6) ; CSEL X6,X6,X16,LS
      (egcl.abi::a64-add-imm c 0 0 (- 16 egcl.abi::+heap-tag+))
      (egcl.abi::a64-add c 7 0 7)
      (egcl.abi::a64-add c 8 0 8)
      (egcl.abi::a64-movz c 9 0)
      (egcl.abi::mark-label c step)
      (egcl.abi::a64 c #x3cc104e0) ; LDR Q0,[X7],#16
      (egcl.abi::a64 c #x3cc10501) ; LDR Q1,[X8],#16
      (egcl.abi::a64 c #x6e211c00) ; EOR V0.16B,V0.16B,V1.16B
      (egcl.abi::a64 c #x4e208c00) ; CMTST V0.16B,V0.16B,V0.16B
      ;; Pack four bits per mismatch in little-endian address order.
      (egcl.abi::a64 c #x0f0c8400) ; SHRN V0.8B,V0.8H,#4
      (egcl.abi::a64 c #x9e660010) ; FMOV X16,D0
      (egcl.abi::a64 c #xdac00210) ; RBIT X16,X16
      (egcl.abi::a64 c #xdac01210) ; CLZ X16,X16
      (egcl.abi::a64-lsr c 16 16 2)
      (egcl.abi::a64-add c 9 9 16)
      (egcl.abi::a64-cmp-imm c 16 16)
      (egcl.abi::a64-branch c :ne done)
      (egcl.abi::a64-cmp c 9 6)
      (egcl.abi::a64-branch c :lo step)
      (egcl.abi::mark-label c done)
      (egcl.abi::a64-cmp c 9 6)
      (egcl.abi::a64 c #x9a869120) ; CSEL X0,X9,X6,LS
      (egcl.abi::a64-lsl c 0 0 1)
      (egcl.abi::risc-count c 1)
      (egcl.abi::a64-epilogue c egcl.abi::+status-normal+)
      (egcl.abi::mark-label c miss))))

(defun aarch64-octet-slice (core)
  ;; A terminal reduction with two independent counters. Check the
  ;; accumulator, both strides, and the assertions on the initial and
  ;; updated array index. No other effect may be skipped.
  (unless (and (= 3 (core-function-arity core)) (not (core-function-minimum core))
               (not (core-function-rest-p core)))
    (return-from aarch64-octet-slice nil))
  (multiple-value-bind (ops checks) (integer-entry-checks core)
    (let ((live '(0 1 2)))
      (labels ((check (ok) (unless ok (return-from aarch64-octet-slice nil)))
               (take (op)
                 (let ((row (pop ops))) (check (eq (second row) op)) row))
               (temp (row)
                 (check (not (member (third row) live)))
                 (third row))
               (local (op)
                 (let ((row (take op)))
                   (push (temp row) live)
                   row))
               (bound (home)
                 (let ((range (assoc home checks)))
                   (check (and (eql (second range) 0)
                               (typep (third range) '(unsigned-byte 29))))
                   (third range)))
               (assert-index (home)
                 (let ((test (second ops)) (rest (integer-assertion-tail ops)))
                   (check rest)
                   (temp (first ops))
                   (temp test)
                   (check (and (eql (fourth test) home)
                               (eql (sixth test) 0)
                               (typep (seventh test) '(unsigned-byte 29))))
                   (setf ops rest)
                   (seventh test)))
               (one ()
                 (let ((row (take :constant)))
                   (check (eql (fourth row) 1))
                   (temp row)))
               (add (left right)
                 (let ((row (take :add)))
                   (check (and (eql (fourth row) left) (eql (fifth row) right)))
                   (third row)))
               (assign-home (home value)
                 (check (equal (cddr (take :copy)) (list home value)))))
        (check (= (length checks) 2))
        (let* ((initial (local :copy)) (j (third initial)) (start (fourth initial))
               (sum (local :constant)) (s (third sum)) (max-j (assert-index j))
               (count (local :copy)) (n (fourth count)) (index (local :constant))
               (i (third index)) (head (third (take :label))))
          (check (and (member start '(0 1 2)) (member n '(0 1 2)) (/= start n)
                      (eql (fourth sum) 0) (eql (fourth index) 0)))
          (take :poll)
          (let* ((exit (take :exit-ge)) (read (take :aref)) (vec (- 3 start n))
                 (total (add s (temp read))))
            (check (and (eql (third exit) i) (eql (fourth exit) (third count))
                        (eql (fourth read) vec) (eql (fifth read) j)
                        (not (member total live))))
            (assign-home s total)
            (let* ((next (add j (one))) (save (take :copy)) (v (temp save)))
              (check (and (not (member next live)) (eql next (fourth save))))
              (push v live)
              (check (= max-j (assert-index v)))
              (assign-home j v)
              (pop live))
            (check (and (= i (add i (one)))
                        (eq (third (take :jump)) head)
                        (eq (third (take :label)) (fifth exit))
                        (equal (cddr (take :return)) (list s))
                        (<= (bound n) 512)))
            (list vec start n (bound start) (bound n) max-j)))))))

(defun emit-aarch64-octet-slice (c slice load)
  ;; At most 512 bytes between polls. All misses restart with the
  ;; original argument homes, including a failed final index update.
  (destructuring-bind (vec start n max-start max-n max-j) slice
    (let ((miss (gensym)) (tail (gensym)) (step (gensym)) (done (gensym)))
      (aarch64-octet-entry c load vec miss)
      (aarch64-bounded-argument c load 7 start max-start miss)
      (aarch64-bounded-argument c load 8 n max-n miss)
      (egcl.abi::a64-add c 6 7 8)
      (egcl.abi::a64-load-constant c 16 (* 2 max-j))
      (egcl.abi::a64-cmp c 6 16)
      (egcl.abi::a64-branch c :hi miss)
      (egcl.abi::a64-ldr c 9 0 (- 8 egcl.abi::+heap-tag+))
      (egcl.abi::a64-cmp c 6 9)
      (egcl.abi::a64-branch c :hi miss)
      (egcl.abi::a64-lsr c 7 7 1)
      (egcl.abi::a64-add c 0 0 7)
      (egcl.abi::a64-add-imm c 0 0 (- 16 egcl.abi::+heap-tag+))
      (egcl.abi::a64-movz c 7 0)
      (egcl.abi::a64-lsr c 6 8 5)
      (egcl.abi::a64-cbz c 6 tail)
      (egcl.abi::a64-sum-octet-blocks c 6 7)
      (egcl.abi::mark-label c tail)
      (egcl.abi::a64-and-imm c 8 8 31)
      (egcl.abi::a64-cbz c 8 done)
      (egcl.abi::mark-label c step)
      (egcl.abi::a64-ldrb c 9 0 0)
      (egcl.abi::a64-add c 7 7 9)
      (egcl.abi::a64-add-imm c 0 0 1)
      (egcl.abi::a64-add-imm c 8 8 -2)
      (egcl.abi::a64-cbnz c 8 step)
      (egcl.abi::mark-label c done)
      (egcl.abi::a64-add c 0 7 7)
      (egcl.abi::risc-count c 1)
      (egcl.abi::a64-epilogue c egcl.abi::+status-normal+)
      (egcl.abi::mark-label c miss))))

(defun aarch64-xor-loop (machine schedule region)
  ;; Enter once, on fallthrough from the preheader. Backedges target the
  ;; original label. No unboxed FP value may span the C helper call.
  (let* ((head (natural-loop-header region)) (pre (natural-loop-preheader region))
         (label (first (bb-instructions head))) (poll (second (bb-instructions head)))
         (allocation (machine-function-assignment machine))
         (singles (assignment-singles allocation)))
    (when (and pre poll (eq (instruction-op label) :label) (eq (instruction-op poll) :poll)
               (or (null singles) (zerop (hash-table-count singles)))
               (= 2 (length (bb-incoming head)))
               (eq :next (arc-kind (first (bb-outgoing pre))))
               (eq :jump (arc-kind (first (natural-loop-backedges region))))
               (not (gethash (instruction-id label) (move-schedule-after schedule)))
               (not (gethash (instruction-id poll) (move-schedule-before schedule)))
               (let* ((ops (core-function-operations (cfg-core (machine-function-cfg machine))))
                      (prev (car (last (bb-instructions pre)))))
                 (and prev (eql (instruction-id label)
                                (first (second (member (instruction-id prev) ops :key #'first)))))))
      (let ((frame (gethash (resume-state-key (instruction-before poll))
                            (assignment-recipes allocation))))
        (when frame
          (multiple-value-bind (args limit mirrors)
              (assigned-xor-loop machine region frame #'aarch64-assigned-register)
            (when (and args (typep limit '(integer 1024 1073741823))
                       (every (lambda (loc) (member (first loc) '(:slot :spill :reg))) args))
              (list (instruction-id label) args limit mirrors))))))))

(defun emit-aarch64-xor-loop (c homes load store plan)
  (destructuring-bind (label args limit mirrors) plan
    (declare (ignore label))
    (destructuring-bind (hi lo index counter &rest other)
        (mapcar #'aarch64-assigned-register args)
      (declare (ignore other))
      (let* ((scalar (gensym)) (again (gensym))
             ;; X7 is allocatable too. Save the whole volatile bank
             ;; outside the seven-word input to the noncollecting call.
             (saved (loop for r in (register-bank :aarch64) when (< r 19) collect r))
             (frame (* 16 (ceiling (+ 7 (length saved)) 2))))
        (flet ((move (dst src)
                 (encode-assigned-move-aarch64 c homes load store dst src)))
          ;; Only skip the index assertion when even the last increment
          ;; fits. Bounding all operands to 30 bits also proves no wrap.
          (move '(:reg 9) (fifth args))
          (dolist (r (list index counter 9))
            (aarch64-test-fixnum c r scalar)
            (egcl.abi::a64-lsr c 16 r 31)
            (egcl.abi::a64-cbnz c 16 scalar))
          (egcl.abi::a64-subs c 9 9 counter)
          (egcl.abi::a64-branch c :lo scalar)
          (egcl.abi::a64-cmp-imm c 9 2048)
          (egcl.abi::a64-branch c :lo scalar)
          (egcl.abi::a64-add c 9 9 index)
          (egcl.abi::a64-load-constant c 16 (* 2 limit))
          (egcl.abi::a64-cmp c 9 16)
          (egcl.abi::a64-branch c :hi scalar)
          (egcl.abi::mark-label c again)
          (egcl.abi::a64-ldrb c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-poll-requested+)
          (egcl.abi::a64-cbnz c 16 scalar)
          (egcl.abi::a64-sp-adjust c (- frame))
          (loop for reg in saved for offset from 56 by 8
                do (egcl.abi::a64-str c reg egcl.abi::+a64-sp+ offset))
          (loop for arg in args for offset from 0 by 8 do
            (move '(:reg 0) arg)
            (egcl.abi::a64-str c 0 egcl.abi::+a64-sp+ offset))
          (egcl.abi::a64-mov c 0 egcl.abi::+a64-exec+)
          (egcl.abi::a64-movz c 1 8)
          (egcl.abi::a64-mov c 2 egcl.abi::+a64-sp+)
          (egcl.abi::a64-movz c 3 7)
          (egcl.abi::a64-call-helper c egcl.abi::+exec-install-code+)
          (loop for reg in saved for offset from 56 by 8
                do (egcl.abi::a64-ldr c reg egcl.abi::+a64-sp+ offset))
          (egcl.abi::a64-sp-adjust c frame)
          ;; NIL declines the block without effects. Otherwise unpack
          ;; (progress << 33) | (high << 17) | (low << 1).
          (aarch64-test-fixnum c 0 scalar)
          (egcl.abi::a64-lsr c 9 0 33)
          (egcl.abi::a64-lsl c 9 9 1)
          (egcl.abi::a64-add c index index 9)
          (egcl.abi::a64-add c counter counter 9)
          (egcl.abi::a64-lsl c lo 0 47)
          (egcl.abi::a64-lsr c lo lo 47)
          (egcl.abi::a64-lsl c hi 0 31)
          (egcl.abi::a64-lsr c hi hi 48)
          (egcl.abi::a64-lsl c hi hi 1)
          (loop for (dst src) in mirrors do (move dst src))
          (egcl.abi::a64-branch c :al again)
          (egcl.abi::mark-label c scalar))))))

(defun emit-assigned-aarch64 (machine &key force-exit inline-encoder osr-entries helper)
  (assert (eq :aarch64 (machine-function-target machine)))
  (assert (<= (count-if #'identity (list force-exit inline-encoder)) 1))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (homes (core-function-homes core))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         ;; The T1 frame can fit even when T2 needs too many spills.
         (frame-words (let ((words (+ homes (assignment-spill-count plan))))
                        (when (> words egcl.abi::+home-limit+)
                          (error 't2-decline :name (core-function-name core)
                                             :site words :operation :frame-limit))
                        words))
         (schedule (schedule-assignment machine)) (numeric-stubs nil)
         (scan-p (and helper (not (or osr-entries force-exit inline-encoder
                                      (machine-function-osr-headers machine)
                                      (cfg-origins cfg) egcl.abi::*profile-t1*))))
         (octets (when scan-p (bounded-octet-scan core (machine-function-sites machine))))
         (slice (when scan-p (aarch64-octet-slice core)))
         (widen (when (and scan-p (not octets) (not slice))
                  (loop for region in (machine-function-regions machine)
                        thereis (aarch64-widen-loop machine schedule region))))
         (xor-loop (when (and scan-p (not octets) (not slice) (not widen)
                              (find :logxor (core-function-operations core) :key #'second))
                     (loop for region in (machine-function-regions machine)
                           thereis (aarch64-xor-loop machine schedule region))))
         (field-checks (when helper (aarch64-field-checks machine)))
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
                 (encode-guarded-operation-aarch64 machine op c load store inline-encoder exits helper field-checks)
                 (encode-assigned-operation-aarch64 machine op c load store)))
           (shuffle (phase id c load store &optional bad-number)
             (flet ((moves (pairs)
                      (loop for (dst src) in pairs
                            do (encode-assigned-move-aarch64 c homes load store dst src))))
               (when (and recipe (eql id (third force-exit))
                          (eq phase (if (eq (fourth force-exit) :before) :before :after)))
                 ;; Before snapshots follow input splits. After snapshots
                 ;; precede normal edge moves and follow result publication.
                 (when (eq phase :before)
                   (moves (gethash id (move-schedule-before schedule))))
                 (emit-recipe-exit-aarch64 c core recipe id (fourth force-exit) load store)
                 (return-from shuffle t))
               (ecase phase
                 (:leaf
                  (encode-aarch64-leaf (gethash id (move-schedule-leaves schedule))
                                       bad-number c homes load store))
                 (:numeric
                  (destructuring-bind (kind overflow transfer failure) bad-number
                    (declare (ignore overflow))
                    (let ((leaf (gethash id (move-schedule-leaves schedule))))
                      ;; Overflow recovers LHS and joins the helper,
                      ;; which returns a bignum instead of failing.
                      (let ((miss (gensym)) (done (gensym)) (undo (gensym)))
                        (destructuring-bind (lhs rhs) (assigned-leaf-inputs leaf)
                          (moves (list (list '(:reg 0) lhs) (list '(:reg 9) rhs))))
                        (aarch64-test-fixnum c 0 miss)
                        (aarch64-test-fixnum c 9 miss)
                        (if (eq kind :add)
                            (egcl.abi::a64-adds c 0 0 9)
                            (egcl.abi::a64-subs c 0 0 9))
                        (egcl.abi::a64-branch c :vs undo)
                        (egcl.abi::mark-label c done)
                        (moves (list (list (assigned-leaf-output leaf) '(:reg 0))))
                        (push (list miss done id kind transfer undo failure) numeric-stubs)))))
                 (:single
                  (let ((choice (and (assignment-singles plan) (gethash id (assignment-singles plan)))))
                    (when choice
                      (encode-assigned-single-aarch64 machine choice c homes load store bad-number))))
                 (:inline-guard (funcall inline-encoder :guard id c load store) t)
                 ((:prefix :result)
                  (let ((fixed (gethash id (assignment-fixed plan))))
                    (when fixed
                      (moves (if (eq phase :prefix) (fixed-transfer-prefix fixed)
                                 (list (fixed-transfer-result fixed))))
                      t)))
                 (:landing nil)
                 (:entry
                  (when octets (emit-aarch64-octet-scan c octets load))
                  (when slice (emit-aarch64-octet-slice c slice load))
                  (unless checks (moves (move-schedule-entry schedule))))
                 (:before
                  (when (and checks (= id (caar ops)))
                    (aarch64-entry-checks c core checks load id inline-encoder)
                    (moves (move-schedule-entry schedule)))
                  (let ((exit (gethash id exits))
                        (op (gethash id (machine-function-sites machine))))
                    ;; A stronger scalar proof can remove the last guard.
                    (when (and exit (not (and op (guarded-operation-p op))))
                      (let ((skip (gensym)))
                        (egcl.abi::a64-branch c :al skip)
                        (egcl.abi::mark-label c exit)
                        (emit-frame-exit-aarch64 c homes (core-function-minimum core) id :before)
                        (egcl.abi::mark-label c skip))))
                  (when (and widen (eql id (first widen)))
                    (emit-aarch64-widen c widen homes load store))
                  (moves (gethash id (move-schedule-before schedule)))
                  (when (and xor-loop (eql id (first xor-loop)))
                    (emit-aarch64-xor-loop c homes load store xor-loop)))
                 ((:distance :compare)
                  (let ((test (gethash id (move-schedule-comparisons schedule))))
                    (when test
                      (let* ((left (assigned-comparison-left test))
                             (right (assigned-comparison-right test))
                             (a (or (aarch64-assigned-register left) 9))
                             (b (or (and (eq phase :compare) (aarch64-assigned-register right)) 0)))
                        (moves (list (list (list :reg a) left) (list (list :reg b) right)))
                        (when bad-number
                          (loop for r in (list a b) for bit from 0
                                unless (logbitp bit (assigned-comparison-fixnum-mask test))
                                  do (aarch64-test-fixnum c r bad-number)))
                        (if (eq phase :distance)
                            (progn (egcl.abi::a64-sub c b b a)
                                   (egcl.abi::a64-cmp-imm c b 8))
                            (egcl.abi::a64-cmp c a b)))
                      t)))
                 (:save-poll
                  ;; Only register-to-slot stores before the helper call.
                  (moves (gethash id (move-schedule-poll-saves schedule))))
                 (:after-poll
                  (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
                        do (encode-assigned-move-aarch64 c homes load store reg slot)))
                 (:after (moves (gethash id (move-schedule-after schedule))))
                 (:stubs
                  (loop for (miss done site kind transfer undo failure) in numeric-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; Invert the wrapped add/sub modulo 2^64. X9 still
                    ;; holds RHS, so the tag-miss path sees both originals.
                    (egcl.abi::mark-label c undo)
                    (if (eq kind :add)
                        (egcl.abi::a64-sub c 0 0 9)
                        (egcl.abi::a64-add c 0 0 9))
                    (egcl.abi::mark-label c miss)
                    (moves saves)
                    ;; Noncollecting arithmetic(exec, lhs, rhs, op). The
                    ;; host helper clobbers its inputs, so a failure edge
                    ;; keeps them below SP for the Lisp call.
                    (when failure (egcl.abi::a64 c #xa9bf27e0))      ; STP X0,X9,[SP,#-16]!
                    (egcl.abi::a64-mov c 2 9)
                    (egcl.abi::a64-mov c 1 0)
                    (egcl.abi::a64-mov c 0 egcl.abi::+a64-exec+)
                    (egcl.abi::a64-movz c 3 (if (eq kind :add) 0 1))
                    (egcl.abi::a64-call-helper c egcl.abi::+exec-arithmetic+)
                    (if failure
                        (let ((ok (gensym)))
                          (egcl.abi::a64-ldr c 16 egcl.abi::+a64-exec+ egcl.abi::+exec-pending+)
                          (egcl.abi::a64-cbz c 16 ok)
                          (egcl.abi::a64 c #xa8c107e0)                ; LDP X0,X1,[SP],#16
                          (egcl.abi::a64-branch c :al failure)
                          (egcl.abi::mark-label c ok)
                          (egcl.abi::a64-add-imm c egcl.abi::+a64-sp+ egcl.abi::+a64-sp+ 16))
                        (egcl.abi::risc-pending c transfer))
                    (loop for (slot reg) in saves
                          do (encode-assigned-move-aarch64 c homes load store reg slot))
                    (egcl.abi::a64-branch c :al done))
                  (when inline-encoder (funcall inline-encoder :stubs nil c load store))
                  (when osr-entries (funcall osr-entries c load store))
                  (loop for (label pairs target) in (move-schedule-stubs schedule) do
                    (egcl.abi::mark-label c label)
                    (moves pairs)
                    (egcl.abi::a64-branch c :al target)))))))
      (egcl.abi::emit-baseline
       (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
       frame-words ops
       (core-function-minimum core) (core-function-rest-p core)
       (machine-function-sites machine) #'encode nil #'shuffle (move-schedule-leaves schedule)))))

;;; Install guards only at sites with a dominant fixnum pair. Samples
;;; describe the original Core and never prove a tag or an arithmetic
;;; result. A failed check resumes at that operation in T1.
#+egcl
(defun compile-linked-t2 (definition revision observations)
  (let ((core (linked-core definition revision)))
    (when core
      (flet ((emit (body site)
               (multiple-value-bind (cfg regions analysis)
                   (build-analyzed-ssa body definition revision)
                 (let* ((sites (apply-operand-observations cfg observations))
                        (machine (select-machine-function cfg regions analysis :aarch64
                                                          (and sites :profile))))
                   (attach-assignment (attach-liveness machine) (register-bank :aarch64))
                   (let* ((words (+ (core-function-homes body)
                                    (assignment-spill-count (machine-function-assignment machine))))
                          (egcl.abi::*a64-stack-rest-site*
                            (and site (<= (+ words (mod words 2) (* 2 egcl.abi::+stack-rest-limit+))
                                          egcl.abi::+home-limit+) site)))
                     (coerce (emit-assigned-aarch64 machine) 'simple-vector))))))
        ;; An exit shrinks the frame to T1's size. Never publish a body
        ;; that might leave live pointers into the discarded rest area.
        (let ((site (core-function-stack-rest-site core)))
          (or (and site
                   (let* ((*frame-exits* 0) (code (emit core site)))
                     (and (zerop *frame-exits*) code)))
              (emit (if site (linked-core definition revision) core) nil)))))))

#+egcl
(defun aarch64-unary-step (ops input)
  ;; Match the whole arithmetic suffix, with no other effects. OPERANDS
  ;; may be reversed, including subtraction from a literal.
  (let* ((constant (first ops)) (op (second ops)) (literal (third constant)))
    (when (and (= (length ops) 3) (eq (second constant) :constant)
               (typep (fourth constant) 'fixnum) (not (eql input literal))
               (member (second op) '(:add :sub))
               (equal (cdr (third ops)) (list :return (third op))))
      (cond ((and (eql (fourth op) input) (eql (fifth op) literal))
             (list (second op) (fourth constant)))
            ((and (eql (fourth op) literal) (eql (fifth op) input))
             (list (second op) (fourth constant) t))))))

#+egcl
(defun aarch64-named-path (core candidate)
  ;; Restrict speculation to pure arithmetic so every miss can restart
  ;; at the original call with all staged arguments intact. The whole
  ;; leaf must compute from X0 and literals. Extra arguments can only
  ;; be ignored when there are no entry checks to perform.
  (let* ((site (first candidate)) (call (assoc site (core-function-operations core)))
         (child (unpack-core-fields 'callee (third candidate)))
         (ops (core-function-operations child))
         (nested (fifth candidate)))
    (when (and (not nested) (= (length call) 5) (eq (second call) :call)
               (fixed-core-p child 1) (not (member site (core-function-notinline core))))
      (multiple-value-bind (expr bounds) (adjusted-integer-expression child)
        (when expr
          (return-from aarch64-named-path
            (list site (list (fourth call)) (append expr (list (second (aref bounds 0)))))))))
    (when (and (<= 5 (length call) 6) (fixed-core-p child (- (length call) 4))
               (null (core-function-types child))
               (member (second call) '(:call :forward-call))
               (not (member site (core-function-notinline core))))
      (if nested
          (let* ((leaf (unpack-core-fields 'leaf (third nested)))
                 (edge (assoc (first nested) ops))
                 (first-step (aarch64-unary-step (core-function-operations leaf) 0))
                 (second-step (aarch64-unary-step (remove edge ops) (third edge))))
            (when (and (fixed-core-p leaf 1) (null (core-function-types leaf)) first-step second-step
                       (eq (second edge) :call) (equal (cddddr edge) '(0))
                       (or (eq edge (first ops))
                           (and (eq edge (second ops)) (not (eql 0 (third (first ops)))))))
              (list site (list (fourth call) (fourth edge)) (list first-step second-step))))
          (let ((step (aarch64-unary-step ops 0)))
            (when step (list site (list (fourth call)) (list step))))))))

#+egcl
(defun aarch64-buffer-sites (core imports)
  (let ((sites nil))
    (when (vectorp imports)
      (dolist (op (core-function-operations core))
        (when (and (member (second op) '(:call :save-call :forward-call))
                   (not (member (first op) (core-function-notinline core))))
          (let* ((slot (fourth op)) (count (length (cddddr op)))
                 (definition (and (< slot (length imports)) (aref imports slot))))
            (when (and definition (plusp definition) (member count '(2 3)))
              (let* ((body (funcall 'linked-core definition 1 (if (= count 2) :copy :structure)))
                     (desc (buffer-prefix body count)))
                (when (member (car desc) '(:buffer-read :buffer-write))
                  (push (list (first op) slot definition desc) sites))))))))
    sites))

#+egcl
(defun aarch64-inline-writer (c slot desc)
  ;; Preserve both arguments on a miss. General fields can alternate
  ;; between pointers and fixnums, so keep the mapped barrier call live.
  (let ((miss (gensym)) (hit (gensym)))
    (egcl.abi::a64-mov c 7 0)
    (aarch64-guard-field c (list slot desc) 7 1
                         (lambda (dst src) (egcl.abi::a64-mov c (second dst) src))
                         miss nil)
    (egcl.abi::a64-branch c :al hit)
    (egcl.abi::mark-label c miss)
    (egcl.abi::a64-mov c 0 7)
    hit))

#+egcl
(defun compile-helper-aarch64 (core observations indirect imports readers)
  ;; Helper rows have six fields, unlike linked profiles. Do not infer
  ;; fixnums at unobserved sites or retry a previously failed guess.
  (multiple-value-bind (cfg regions analysis) (build-analyzed-ssa core 1 1)
    (let* ((egcl.abi::*a64-writer*
             (when readers
               (lambda (c id slot)
                 (let ((desc (cdr (assoc slot readers))))
                   (when (and (eq (first desc) :write)
                              (not (member id (core-function-notinline core))))
                     (aarch64-inline-writer c slot desc))))))
           (egcl.abi::*a64-buffers* (aarch64-buffer-sites core imports))
           (egcl.abi::*a64-capture*
             (when (eq (fourth indirect) :capture)
               (let* ((site (first indirect)) (call (assoc site (core-function-operations core)))
                      (leaf (unpack-core-fields 'callee (third indirect)))
                      (operation (and (eq (second call) :invoke)
                                      (not (member site (core-function-notinline core)))
                                      (capture-operation leaf (length (cddddr call)) (fifth indirect)))))
                 (when operation (list site (second indirect) operation)))))
           (egcl.abi::*a64-lender*
             (when (and (eq (fourth indirect) :pair) (null (third indirect)))
               (multiple-value-bind (call allocation args plan) (helper-pair-site core)
                 (declare (ignore allocation args))
                 (when (and plan (eql (first call) (first indirect))
                            (eql (fourth call) (second indirect)))
                   plan))))
           (egcl.abi::*a64-pair*
             (when (eq (fourth indirect) :pair)
               (multiple-value-bind (call allocation args plan) (helper-pair-site core)
                 (declare (ignore args))
                 (let ((results (third indirect)))
                   (when (and (null plan) call (eql (first call) (first indirect))
                              (eql (fourth call) (second indirect))
                              (<= 1 (length results) 3)
                              (every (lambda (home) (member home (cdddr allocation))) results))
                     (list (first allocation) (fourth call) results))))))
           (egcl.abi::*a64-named*
             (when (eq (fourth indirect) :named) (aarch64-named-path core indirect)))
           (egcl.abi::*a64-primary*
             (when (eq (fourth indirect) :primary)
               (let* ((call (assoc (first indirect) (core-function-operations core)))
                      (leaf (unpack-core-fields 'callee (third indirect)))
                      (operation (and (eq (second call) :save-invoke)
                                      (primary-leaf-operation leaf (length (cddddr call))))))
                 (when operation (list (first indirect) (second indirect) operation)))))
           (*speculate-unsampled* nil)
           (*guard-immediates* (null regions))
           (sites (apply-operand-observations cfg observations (constantly t)))
           (ranges (if (find :try-ash (core-function-operations core) :key #'second)
                       (progn (guard-numeric-field-reads cfg regions)
                              (analyze-ranges cfg :regions regions :guard-counters t))
                       analysis))
           (machine (select-machine-function cfg regions ranges :aarch64
                                             (and sites :profile))))
      (declare (special *speculate-unsampled*))
      (attach-assignment (attach-liveness machine) (register-bank :aarch64))
      (coerce (emit-assigned-aarch64 machine :helper t) 'simple-vector))))
