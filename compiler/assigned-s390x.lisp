;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bridge the assigned graph to the s390x object and map writer. Load
;;; after assign.lisp and template-s390x.lisp. This mirrors
;;; assigned-x64.lisp: R2 is the reserved working register like RAX
;;; and R8 the cycle and index scratch like R11. Template operations
;;; still see canonical homes. Values stay in registers only across
;;; selected operations and the moves between them.
(in-package #:egcl.xc)

(defun s390x-assigned-register (loc)
  (case (first loc) (:reg (second loc)) (:scratch 8)))

(defun s390x-assigned-slot (loc homes)
  (ecase (first loc) (:slot (second loc)) (:spill (+ homes (second loc)))))

(defun s390x-home (slot) (- (* egcl.abi::+word+ (1+ slot))))

(defun encode-assigned-move-s390x (c homes load store dst src)
  ;; R8 may be holding the saved side of a parallel copy cycle. Use the
  ;; separately reserved R2 for a memory-to-memory copy.
  (unless (equal dst src)
    (let ((d (s390x-assigned-register dst)) (s (s390x-assigned-register src)))
      (cond ((eq (first src) :immediate)
             (let ((r (or d 2)))
               ;; Immediate sources are mathematical; add the tag here.
               (egcl.abi::s390-load-constant c r (ldb (byte 64 0) (ash (second src) 1)))
               (unless d (funcall store (s390x-assigned-slot dst homes) r))))
            ((and d s) (egcl.abi::s390-lgr c d s))
            (d (funcall load d (s390x-assigned-slot src homes)))
            (t (unless s (funcall load 2 (s390x-assigned-slot src homes)))
               (funcall store (s390x-assigned-slot dst homes) (or s 2)))))))

(defun encode-assigned-single-s390x (machine choice c homes load store bad-number)
  ;; Unboxed singles live in FPRs 2-15. A short BFP value is the high
  ;; word of its FPR, which is where a tagged single keeps its bits.
  (multiple-value-bind (inputs dst) (single-locations machine choice)
    (let* ((op (instruction-op (machine-op-source (single-placement-op choice))))
           (output (single-placement-result choice))
           (r (or output 0)))
      (flet ((input (i)
               (let ((reg (nth i (single-placement-inputs choice))))
                 (when (logbitp i (single-placement-loads choice))
                   (encode-assigned-move-s390x c homes load store '(:reg 2) (nth i inputs))
                   ;; The entire low word is the immediate single tag.
                   (egcl.abi::s390-ril c #xc2f 2 egcl.abi::+single-tag+) ; CLFI
                   (egcl.abi::s390-branch c 7 bad-number)
                   (egcl.abi::s390-rre c #xb3c1 reg 2))                  ; LDGR
                 reg)))
        (let ((a (input 0)) (b (input 1)))
          ;; Both operations commute after computed NaNs are canonicalized.
          (when (= r b) (rotatef a b))
          ;; Keep an operand the result overwrites in F0, which holds no
          ;; singles, for the fault check.
          (when (= r a) (egcl.abi::s390-rr c #x28 0 a))                  ; LDR F0
          (unless (= r a) (egcl.abi::s390-rr c #x28 r a))                ; LDR
          (egcl.abi::s390-rre c (ecase op (:single-add #xb30a) (:single-mul #xb317)) r b)
          (egcl.abi::s390-single-fault-check c r (if (= r a) 0 a) (if (= r b) 0 b) bad-number)
          ;; Only further ADD/MUL operations consume the raw register.
          ;; Canonicalize each tagged result, including recovery copies.
          (egcl.abi::s390-rre c #xb302 r r)                              ; LTEBR
          (egcl.abi::s390-rre c #xb3cd 2 r)                              ; LGDR R2
          (egcl.abi::s390-ri c #xa74 14 5)                               ; BRC over NaN
          (egcl.abi::s390-ril c #xc08 2 #x7fc00000)                      ; IIHF
          (egcl.abi::s390-ril c #xc09 2 egcl.abi::+single-tag+)          ; IILF
          (encode-assigned-move-s390x c homes load store dst '(:reg 2))
          t)))))

(defun s390x-vector-read (c owner index result)
  ;; LG result,9(index*4,owner) with the tagged index scaled in R9.
  (egcl.abi::octets c #xeb (logior (ash 9 4) index) 0 2 0 #x0d) ; SLLG R9,INDEX,2
  (egcl.abi::s390-rxy c #xe304 result (- 16 egcl.abi::+heap-tag+) owner 9))

(defun s390x-test-fixnum (c reg failure)
  (egcl.abi::s390-ri c #xa71 reg egcl.abi::+fixnum-mask+) ; TMLL
  (egcl.abi::s390-branch c 7 failure))

(defun s390x-small-product (c miss)
  ;; R2 = R2 * R8 for fixnums whose values fit 32 bits. Leave both
  ;; operands intact for the exact helper on a miss. R0 and R9 are
  ;; scratch. The one product of two such values beyond a fixnum is
  ;; (-2^31)^2, whose tagged form wraps to the most negative doubleword.
  (egcl.abi::octets c #xeb #x92 0 1 0 #x0a)                ; SRAG R9,R2,1
  (egcl.abi::s390-rre c #xb930 9 9)                        ; CGFR: fits 32 bits?
  (egcl.abi::s390-branch c 7 miss)
  (egcl.abi::octets c #xeb #x08 0 1 0 #x0a)                ; SRAG R0,R8,1
  (egcl.abi::s390-rre c #xb930 0 0)                        ; CGFR
  (egcl.abi::s390-branch c 7 miss)
  (egcl.abi::s390-rre c #xb90c 9 8)                        ; MSGR R9,R8
  (egcl.abi::s390-rre c #xb903 0 9)                        ; LCGR: CC3 for the wrapped one
  (egcl.abi::s390-branch c 1 miss)
  (egcl.abi::s390-lgr c 2 9))

(defun encode-s390x-immediate-leaf (kind leaf c homes load store)
  ;; Selection proved the input a fixnum and the result in range, so
  ;; there is no failure edge. Write the assigned register directly.
  (destructuring-bind (src (tag amount)) (assigned-leaf-inputs leaf)
    (assert (eq tag :immediate))
    (let* ((dst (assigned-leaf-output leaf))
           (r (or (s390x-assigned-register dst) 2))
           (a (or (s390x-assigned-register src) 2)))
      (flet ((shift (low)
               (egcl.abi::octets c #xeb (logior (ash r 4) a) 0 amount 0 low)))
        (cond ((eq :multiply (assigned-leaf-interval-proof leaf))
               (encode-assigned-move-s390x c homes load store (list :reg r) src)
               (egcl.abi::s390-ril c #xc20 r amount))         ; MSGFI
              (t
               (encode-assigned-move-s390x c homes load store (list :reg a) src)
               (cond ((eq kind :rational-product) (shift #x0d)) ; SLLG
                     (t (shift #x0a)                           ; SRAG
                        (egcl.abi::s390-ri c #xa57 r -2))))))   ; NILL: clear the tag
      (when dst (encode-assigned-move-s390x c homes load store dst (list :reg r))))))

(defun encode-assigned-operation-s390x (machine op c load store)
  ;; Pruning keeps a dead site for recovery but removes its operands.
  (when (eq (machine-op-opcode op) :dead)
    (return-from encode-assigned-operation-s390x))
  (let* ((plan (machine-function-assignment machine))
         (homes (core-function-homes (cfg-core (machine-function-cfg machine))))
         (point (gethash op (live-plan-positions (machine-function-liveness machine))))
         (dst (assigned-location plan (first (machine-op-outputs op)) (+ point 2)))
         (inputs (loop for name in (machine-op-inputs op)
                       collect (assigned-location plan name point)))
         (lhs (first inputs)) (rhs (second inputs))
         (code (case (machine-op-opcode op)
                 ;; A later nonnegative mask makes the wrapped bits exact.
                 (:low-add :add) (:low-sub :sub) (:low-and :logand)
                 (t (machine-op-opcode op))))
         (imm (machine-op-immediate op))
         ;; A noncommutative operation can reuse the dying RHS register
         ;; only after its value has been consumed. Use R2 in that case.
         (result (if (and (s390x-assigned-register dst)
                          (or (not (equal dst rhs)) (equal lhs rhs)))
                     dst '(:reg 2)))
         (r (s390x-assigned-register result)))
    (flet ((move (to from) (encode-assigned-move-s390x c homes load store to from)))
      (when (eq (first dst) :immediate)
        (assert (and (eq code :literal) (= imm (second dst))))
        (return-from encode-assigned-operation-s390x))
      (when (eq code :vector-read)
        (let ((owner (or (and *direct-operands* (s390x-assigned-register lhs)) 2))
              (index (or (and *direct-operands* (s390x-assigned-register rhs)) 8))
              (out (or (and *direct-operands* (s390x-assigned-register dst)) 2)))
          (move (list :reg owner) lhs)
          (move (list :reg index) rhs)
          (s390x-vector-read c owner index out)
          (return-from encode-assigned-operation-s390x (move dst (list :reg out)))))
      (when (eq code :copy)
        (return-from encode-assigned-operation-s390x (move dst lhs)))
      (when (eq code :low-product)
        (if imm
            (progn (move result lhs)
                   (egcl.abi::s390-ril c #xc20 r imm))         ; MSGFI
            (let ((b (or (s390x-assigned-register rhs) 8)))
              ;; Remove one tag factor before the wrapping product.
              (move (list :reg b) rhs)
              (egcl.abi::octets c #xeb (logior #x90 b) 0 1 0 #x0a) ; SRAG R9,B,1
              (move result lhs)
              (egcl.abi::s390-rre c #xb90c r 9)))              ; MSGR
        (return-from encode-assigned-operation-s390x (move dst result)))
      (if (eq code :literal)
          (egcl.abi::s390-load-constant c r (ldb (byte 64 0) (ash imm 1)))
          (progn
            (assert (eql 0 (machine-op-tie op)))
            ;; Build the literal in a fresh result register, without a copy.
            (when (and imm (member code '(:logand :logior :logxor)) (s390x-assigned-register lhs)
                       (not (equal result lhs)))
              (egcl.abi::s390-load-constant c r (ldb (byte 64 0) imm))
              (egcl.abi::s390-rre c (ecase code (:logand #xb980) (:logior #xb981) (:logxor #xb982))
                                  r (second lhs))
              (return-from encode-assigned-operation-s390x (move dst result)))
            (move result lhs)
            (cond ((and imm (member code '(:add :sub)) (typep (if (eq code :sub) (- imm) imm)
                                                               '(signed-byte 32)))
                   (egcl.abi::s390-ril c #xc28 r (if (eq code :sub) (- imm) imm))) ; AGFI
                  (imm
                   (egcl.abi::s390-load-constant c 0 (ldb (byte 64 0) imm))
                   (egcl.abi::s390-rre c (ecase code (:add #xb908) (:sub #xb909) (:logand #xb980)
                                                  (:logior #xb981) (:logxor #xb982))
                                       r 0))
                  ((s390x-assigned-register rhs)
                   (egcl.abi::s390-rre c (ecase code (:add #xb908) (:sub #xb909) (:logand #xb980)
                                                  (:logior #xb981) (:logxor #xb982))
                                       r (second rhs)))
                  (t
                   (egcl.abi::s390-rxy c (ecase code (:add #xe308) (:sub #xe309) (:logand #xe380)
                                                  (:logior #xe381) (:logxor #xe382))
                                       r (s390x-home (s390x-assigned-slot rhs homes))
                                       egcl.abi::+s390-fp+)))))
      (move dst result))))

(defun resize-assigned-frame-s390x (c homes minimum)
  ;; OSR and recovery both move the raw count before any spill or
  ;; safepoint can touch its former address. R0 is free here.
  (when minimum (egcl.abi::s390-lg c 0 0 egcl.abi::+s390-sp+))
  (egcl.abi::s390-rxy c #xe371 egcl.abi::+s390-sp+ (- (egcl.abi::entry-frame-size homes minimum))
                      egcl.abi::+s390-fp+)                ; LAY R15,-size(R11)
  (when minimum (egcl.abi::s390-stg c 0 0 egcl.abi::+s390-sp+)))

(defun emit-frame-exit-s390x (c homes minimum id phase)
  (incf *frame-exits*)
  (resize-assigned-frame-s390x c homes minimum)
  ;; Count the exit and preserve the exact tagged extent, even when
  ;; alignment hides a word, before resuming the pinned T1 body.
  (let ((d egcl.abi::+exec-deopts+))
    (egcl.abi::octets c #xeb 1 (logior #xd0 (ldb (byte 4 8) d)) (ldb (byte 8 0) d) 0 #x7a) ; AGSI
    (egcl.abi::octets c #x41 #x80 (logior #xd0 (ldb (byte 4 8) d)) (ldb (byte 8 0) d)))  ; LA R8
  (egcl.abi::s390-ril c #xc01 2 homes)                    ; LGFI R2,HOMES
  (egcl.abi::octets c #xc0 #xf4)                          ; BRCL 15
  (egcl.abi::reference c (ecase phase
                            (:before egcl.abi::+exit-before+)
                            (:after-call egcl.abi::+exit-after-call+)
                            (:after-poll egcl.abi::+exit-after-poll+))
                       id))

(defun restore-tagged-homes-s390x (c core recipe load store)
  (let ((homes (core-function-homes core)))
    (loop for (dst src) in
          (parallel-moves (loop for (home loc) in (frame-recipe-sources recipe)
                                collect (list (list :slot home) loc)))
          do (encode-assigned-move-s390x c homes load store dst src))))

(defun emit-recipe-exit-s390x (c core recipe id phase load store)
  (restore-tagged-homes-s390x c core recipe load store)
  (emit-frame-exit-s390x c (core-function-homes core) (core-function-minimum core) id phase))

;;; Bits a signed left shift must leave free for a product by FACTOR.
(defun s390x-factor-bits (factor)
  (if (and (plusp factor) (zerop (logand factor (1- factor))))
      (values (1- (integer-length factor)) t)
      (integer-length (abs factor))))

(defun s390x-guard-product (c reg out factor fail)
  ;; SLAG sets condition code 3 when a significant bit is lost. For a
  ;; power of two that is the product. Otherwise |FACTOR| < 2^BITS, so an
  ;; operand which survives the shift cannot overflow the multiply. The
  ;; result is written last and the operand survives every failure.
  (multiple-value-bind (bits power) (s390x-factor-bits factor)
    (egcl.abi::octets c #xeb (logior #x90 reg) 0 bits 0 #x0b) ; SLAG R9,REG,BITS
    (egcl.abi::s390-branch c 1 fail)
    (if power
        (egcl.abi::s390-lgr c out 9)
        (progn (unless (= out reg) (egcl.abi::s390-lgr c out reg))
               (egcl.abi::s390-ril c #xc20 out factor))))) ; MSGFI

(defun s390x-helper-miss (c &optional (site 0))
  ;; Noncollecting compiler service, as X64-HELPER-MISS. All tagged
  ;; operands are back in T1 homes. The PC identifies this exact body.
  (egcl.abi::octets c #xc0 #x40 0 0 0 0)                  ; LARL R4,*
  (egcl.abi::s390-load-constant c 5 site)
  (egcl.abi::s390-lghi c 3 egcl.abi::+install-helper-miss+)
  (egcl.abi::s390-lgr c 2 13)
  (egcl.abi::s390-call-helper c egcl.abi::+exec-install-code+))

(defun encode-guarded-operation-s390x (machine op c load store)
  ;; Return the cold exit (fail undo-label undo id recipe).
  (let* ((plan (machine-function-assignment machine))
         (core (cfg-core (machine-function-cfg machine)))
         (key (resume-state-key (instruction-before (machine-op-source op))))
         (recipe (gethash key (assignment-recipes plan)))
         (at (frame-recipe-point recipe))
         (dst (assigned-location plan (first (machine-op-outputs op)) (+ at 2)))
         (result '(:reg 2)) (fail (gensym)) (repair nil)
         (id (third key)))
    (flet ((move (dst src)
             (encode-assigned-move-s390x c (core-function-homes core) load store dst src))
           (branch (mask target) (egcl.abi::s390-branch c mask target)))
      (destructuring-bind (left &optional right) (machine-op-inputs op)
        (let* ((kind (machine-op-opcode op))
               (imm (and (null right) (machine-op-immediate op)))
               (lhs (assigned-location plan left at))
               (rhs (if imm (list :immediate imm) (assigned-location plan right at))))
          (cond
             ((eq kind :guard-aref)
              (let ((layout (machine-op-immediate op)))
                (move '(:reg 2) lhs)
                (egcl.abi::s390-check-tag c egcl.abi::+heap-tag+ fail)
                (egcl.abi::s390-layout c 2 egcl.abi::+heap-tag+)
                (egcl.abi::s390-ril c #xc2f 8 layout)     ; CLFI
                (branch 7 fail)
                (egcl.abi::s390-check-array-index c (lambda () (move '(:reg 8) rhs)) fail)
                (egcl.abi::s390-array-payload c layout)
                (egcl.abi::s390-array-tag c layout)))
             (imm
              (let* ((a (or (s390x-assigned-register lhs) 2))
                     (step (ash (if (eq kind :guard-sub) (- imm) imm) 1)))
                (move (list :reg a) lhs)
                (unless (logbitp 0 (machine-op-fixnum-mask op)) (s390x-test-fixnum c a fail))
                (if (eq kind :guard-product)
                    (let ((out (or (s390x-assigned-register dst) 2)))
                      (s390x-guard-product c a out imm fail)
                      (setf result (list :reg out)))
                    (multiple-value-bind (out undo) (guard-result-register :s390x kind dst lhs rhs recipe)
                      (setf out (if (zerop out) 2 out) result (list :reg out))
                      (move result (list :reg a))
                      (egcl.abi::s390-ril c #xc28 out step) ; AGFI
                      (when undo (setf repair (list (gensym) :add out (- step))))
                      (branch 1 (if repair (first repair) fail))))))
             (t
              (multiple-value-bind (out undo) (guard-result-register :s390x kind dst lhs rhs recipe)
                (let ((out (if (zerop out) 2 out))
                      (a (or (and *direct-operands* (s390x-assigned-register lhs)) 2))
                      (b (or (and *direct-operands* (s390x-assigned-register rhs)) 8)))
                  (setf result (list :reg out))
                  (move (list :reg a) lhs)
                  (move (list :reg b) rhs)
                  (unless (logbitp 0 (machine-op-fixnum-mask op)) (s390x-test-fixnum c a fail))
                  (unless (logbitp 1 (machine-op-fixnum-mask op)) (s390x-test-fixnum c b fail))
                  ;; ADD can commute when the right input dies into DST.
                  (when (eq undo :right) (rotatef a b))
                  (move result (list :reg a))
                  (egcl.abi::s390-rre c (ecase kind (:guard-add #xb908) (:guard-sub #xb909)) out b)
                  (when undo
                    (setf repair (list (gensym) (if (eq kind :guard-add) #xb909 #xb908) out b)))
                  (branch 1 (if repair (first repair) fail)))))))) ; overflow
      (move dst result)
      (list fail repair id recipe))))

(defun emit-guard-exit-s390x (stub machine c load store inline-encoder exits helper-backoff)
  ;; Only overflow can have destroyed a live input. Tag misses arrive
  ;; with both originals intact and skip the repair.
  (destructuring-bind (fail repair id recipe) stub
    (let ((core (cfg-core (machine-function-cfg machine))))
      (when repair
        (destructuring-bind (label kind out other) repair
          (egcl.abi::mark-label c label)
          (if (eq kind :add)
              (egcl.abi::s390-ril c #xc28 out other)      ; AGFI
              (egcl.abi::s390-rre c kind out other))))
      (egcl.abi::mark-label c fail)
      (let* ((origins (cfg-origins (machine-function-cfg machine)))
             (source (and origins (gethash id origins))))
        (cond (inline-encoder (funcall inline-encoder :exit id c load store))
              (source
               ;; Restore this copy's locations before entering the
               ;; original operation's single verified frame exit.
               (restore-tagged-homes-s390x c core recipe load store)
               (egcl.abi::s390-branch c 15 (gethash source exits)))
              (t
               (restore-tagged-homes-s390x c core recipe load store)
               (when (gethash id exits) (egcl.abi::mark-label c (gethash id exits)))
               (when helper-backoff (s390x-helper-miss c id))
               (emit-frame-exit-s390x c (core-function-homes core) (core-function-minimum core)
                                      id :before)))))))

(defun s390x-entry-checks (c core checks load id inline-encoder helper-backoff)
  ;; The first :before PC owns this exit. All arguments still occupy
  ;; their canonical homes and the body has performed no effects.
  (let ((fail (gensym)) (pass (gensym)))
    (loop for (home . length) in checks do
      (funcall load 2 home)
      (if length
          (progn
            (egcl.abi::s390-check-tag c egcl.abi::+heap-tag+ fail)
            (egcl.abi::s390-layout c 2 egcl.abi::+heap-tag+)
            (egcl.abi::s390-ril c #xc2f 8 egcl.abi::+simple-vector-layout+)
            (egcl.abi::s390-branch c 7 fail)
            (egcl.abi::s390-lg c 8 (- 8 egcl.abi::+heap-tag+) 2)
            (egcl.abi::s390-ril c #xc2e 8 (ash length 1))   ; CLGFI
            (egcl.abi::s390-branch c 4 fail))
          (s390x-test-fixnum c 2 fail)))
    (egcl.abi::s390-branch c 15 pass)
    (egcl.abi::mark-label c fail)
    (if inline-encoder
        (funcall inline-encoder :entry id c load nil)
        (progn
          (when helper-backoff (s390x-helper-miss c))
          (emit-frame-exit-s390x c (core-function-homes core) nil id :before)))
    (egcl.abi::mark-label c pass)))

(defun encode-s390x-leaf (leaf context c homes load store)
  (destructuring-bind (op args bad-list bad-arity bad-number &optional past) context
    (let ((inputs (assigned-leaf-inputs leaf)) (dst (assigned-leaf-output leaf)))
      (flet ((input (reg src)
               (encode-assigned-move-s390x c homes load store (list :reg reg) src)))
        (when inputs (input 2 (first inputs)))
        (ecase op
          (:nil (egcl.abi::s390-lg c 2 egcl.abi::+exec-nil+ 13))
          ((:symbol :string :literal)
           (let ((r (or (s390x-assigned-register dst) 2)))
             (egcl.abi::octets c #xc4 (+ 8 (* 16 r))))
           (egcl.abi::reference c (ecase op (:symbol 2) (:string 9) (:literal 10)) (second args))
           (when (s390x-assigned-register dst) (return-from encode-s390x-leaf)))
          (:character
           (egcl.abi::s390-load-constant c 2 (logior (ash (second args) 4) egcl.abi::+character-tag+)))
          ((:car :cdr :require-cons)
           ;; A linked failure slot reports the operand, which is in R2,
           ;; through the body's unary failure stub, as T1 does.
           (egcl.abi::s390-check-tag
            c egcl.abi::+list-tag+
            (egcl.abi::unary-failure-label c 2 (if (eq op :require-cons) (second args) (third args)) bad-list))
           (if (eq op :require-cons)
               (progn (egcl.abi::s390-compare-nil c 2) (egcl.abi::s390-branch c 8 bad-arity))
               (egcl.abi::s390-lg c 2 (- (if (eq op :car) egcl.abi::+car-offset+
                                             egcl.abi::+cdr-offset+) egcl.abi::+list-tag+) 2)))
          ((:check-end :branch-nil)
           (egcl.abi::s390-compare-nil c 2)
           (if (eq op :branch-nil) (egcl.abi::s390-branch c (if past 7 8) (or past (second args)))
               (egcl.abi::s390-branch c 7 bad-arity)))
          (:tag-test (egcl.abi::s390-tag-test c (fourth args) (lambda () (input 2 (second inputs)))))
          (:fixnum-test (egcl.abi::s390-fixnum-test c (fourth args) (fifth args)
                                                    (lambda () (input 2 (second inputs)))))
          (:char-code (egcl.abi::s390-char-code
                       c (egcl.abi::unary-failure-label c 2 (third args) bad-list)))
          (:code-char (egcl.abi::s390-code-char
                       c (egcl.abi::unary-failure-label c 2 (third args) bad-list)))
          ((:single-bits :bits-single) (egcl.abi::s390-single-cast c op bad-list))
          ((:logand :ash-right)
           (input 8 (second inputs))
           (s390x-test-fixnum c 2 bad-number)
           (s390x-test-fixnum c 8 bad-number)
           (if (eq op :logand)
               (egcl.abi::s390-rre c #xb980 2 8)
               (progn
                 (egcl.abi::s390-ril c #xc2e 8 124)
                 (egcl.abi::s390-branch c 2 bad-number)
                 (egcl.abi::octets c #xeb #x88 0 1 0 #x0c    ; SRLG R8,R8,1
                                     #xeb #x22 #x80 0 0 #x0a) ; SRAG R2,R2,0(R8)
                 (egcl.abi::s390-ri c #xa57 2 -2))))
          ((:complex-real :complex-imag :double-low :double-high)
           (let ((double (member op '(:double-low :double-high))))
             (egcl.abi::s390-check-tag c egcl.abi::+heap-tag+ bad-list)
             (egcl.abi::s390-layout c 2 egcl.abi::+heap-tag+)
             (egcl.abi::s390-ril c #xc2f 8 (if double egcl.abi::+double-layout+ egcl.abi::+complex-layout+))
             (egcl.abi::s390-branch c 7 bad-list)
             (if double
                 (progn
                   (egcl.abi::s390-rxy c #xe316 2 (- (if (eq op :double-low) 12 8) egcl.abi::+heap-tag+) 2)
                   (egcl.abi::octets c #xeb #x22 0 1 0 #x0d))
                 (egcl.abi::s390-lg c 2 (- (if (eq op :complex-real) 8 16) egcl.abi::+heap-tag+) 2)))))
        (when dst (encode-assigned-move-s390x c homes load store dst '(:reg 2)))))))

(defun emit-assigned-s390x (machine &key force-exit inline-encoder osr-entries helper-backoff)
  (assert (eq :s390x (machine-function-target machine)))
  (assert (<= (count-if #'identity (list force-exit inline-encoder)) 1))
  (let* ((cfg (machine-function-cfg machine)) (core (cfg-core cfg))
         (homes (core-function-homes core))
         (plan (verify-assignment machine (machine-function-assignment machine)))
         (schedule (schedule-assignment machine)) (numeric-stubs nil) (guard-stubs nil)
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
                 (push (encode-guarded-operation-s390x machine op c load store)
                       guard-stubs)
                 (encode-assigned-operation-s390x machine op c load store)))
           (shuffle (phase id c load store &optional bad-number)
             (flet ((moves (pairs)
                      (loop for (dst src) in pairs
                            do (encode-assigned-move-s390x c homes load store dst src))))
               (when (and recipe (eql id (third force-exit))
                          (eq phase (if (eq (fourth force-exit) :before) :before :after)))
                 ;; Before snapshots follow input splits. After snapshots
                 ;; precede normal edge moves and follow result publication.
                 (when (eq phase :before)
                   (moves (gethash id (move-schedule-before schedule))))
                 (emit-recipe-exit-s390x c core recipe id (fourth force-exit) load store)
                 (return-from shuffle t))
               (ecase phase
                 (:leaf
                  (encode-s390x-leaf (gethash id (move-schedule-leaves schedule))
                                   bad-number c homes load store))
                 (:numeric
                  (destructuring-bind (kind overflow transfer &optional failure) bad-number
                    (declare (ignore overflow))
                    (let ((leaf (gethash id (move-schedule-leaves schedule))))
                      ;; Overflow recovers LHS and joins the helper,
                      ;; which returns a bignum instead of failing.
                      (let ((miss (gensym)) (done (gensym)) (undo (gensym))
                            (mask (assigned-leaf-fixnum-mask leaf)) (count nil))
                        ;; Only the returning operations save registers.
                        (when (and (member kind '(:rational-product :ash-right))
                                   (eq :immediate (first (second (assigned-leaf-inputs leaf))))
                                   (not (nth-value 1 (gethash id (move-schedule-numeric-saves schedule)))))
                          (encode-s390x-immediate-leaf kind leaf c homes load store)
                          (return-from shuffle nil))
                        (destructuring-bind (lhs rhs) (assigned-leaf-inputs leaf)
                          (moves (list (list '(:reg 2) lhs)))
                          (if (and (member kind '(:add :sub :ash-right)) (eq (first rhs) :immediate))
                              (setf count (second rhs))
                              (moves (list (list '(:reg 8) rhs)))))
                        ;; An earlier check on every path can prove a tag.
                        (unless (logbitp 0 mask) (s390x-test-fixnum c 2 miss))
                        (unless (or count (logbitp 1 mask)) (s390x-test-fixnum c 8 miss))
                        (case kind
                          (:rational-product (s390x-small-product c miss))
                          (:ash-right
                           (if count
                               (egcl.abi::octets c #xeb #x22 0 count 0 #x0a) ; SRAG R2,R2,COUNT
                               (progn
                                 ;; A negative or large count takes the helper.
                                 (egcl.abi::s390-ril c #xc2e 8 124)          ; CLGFI
                                 (egcl.abi::s390-branch c 2 miss)
                                 (egcl.abi::octets c #xeb #x98 0 1 0 #x0c)   ; SRLG R9,R8,1
                                 (egcl.abi::octets c #xeb #x22 #x90 0 0 #x0a))) ; SRAG R2,R2,0(R9)
                           (egcl.abi::s390-ri c #xa57 2 -2))           ; NILL: clear the tag
                          ((:add :sub)
                           (if count
                               (egcl.abi::s390-ril c #xc28 2 (* 2 (if (eq kind :sub) (- count) count))) ; AGFI
                               (egcl.abi::s390-rre c (if (eq kind :add) #xb908 #xb909) 2 8)))
                          (t (egcl.abi::s390-rre c (ecase kind (:add #xb908) (:sub #xb909) (:logand #xb980)
                                                     (:logior #xb981) (:logxor #xb982)) 2 8)))
                        ;; Two fixnums cannot overflow a logical operation.
                        (when (member kind '(:add :sub)) (egcl.abi::s390-branch c 1 undo))
                        (egcl.abi::mark-label c done)
                        (moves (list (list (assigned-leaf-output leaf) '(:reg 2))))
                        (push (list miss done id kind transfer undo failure count) numeric-stubs)))))
                 (:real-compare
                  ;; Set the condition code of A - B. The cold path leaves
                  ;; the sign of the helper's order instead.
                  (let ((test (gethash id (move-schedule-comparisons schedule))))
                    (when test
                      (let* ((left (assigned-comparison-left test))
                             (right (assigned-comparison-right test))
                             (mask (assigned-comparison-fixnum-mask test))
                             (a (or (s390x-assigned-register left) 2))
                             (b (or (s390x-assigned-register right) 8))
                             (miss (gensym)) (done (gensym)))
                        (moves (list (list (list :reg a) left)))
                        (unless (logbitp 0 mask) (s390x-test-fixnum c a miss))
                        (if (eq (first right) :immediate)
                            (progn (egcl.abi::s390-ril c #xc2c a (* 2 (second right))) ; CGFI
                                   (setf b right))
                            (progn (moves (list (list (list :reg b) right)))
                                   (unless (logbitp 1 mask) (s390x-test-fixnum c b miss))
                                   (egcl.abi::s390-rre c #xb920 a b))) ; CGR
                        (egcl.abi::mark-label c done)
                        (unless (= mask 3)
                          (destructuring-bind (kind overflow transfer failure) bad-number
                            (declare (ignore overflow))
                            (push (list miss done id kind transfer nil failure nil a b) numeric-stubs))))
                      t)))
                 (:single
                  (let ((choice (and (assignment-singles plan) (gethash id (assignment-singles plan)))))
                    (when choice
                      (encode-assigned-single-s390x machine choice c homes load store bad-number))))
                 (:inline-guard (funcall inline-encoder :guard id c load store) t)
                 ((:prefix :result)
                  (let ((fixed (gethash id (assignment-fixed plan))))
                    (when fixed
                      (moves (if (eq phase :prefix) (fixed-transfer-prefix fixed)
                                 (list (fixed-transfer-result fixed))))
                      t)))
                 (:landing nil)
                 (:unmoved
                  ;; ID lists a test, its jump and the label between them.
                  (and (notany (lambda (i) (gethash i exits)) id)
                       (null (gethash (first id) (move-schedule-after schedule)))
                       (null (gethash (second id) (move-schedule-before schedule)))
                       (null (gethash (second id) (move-schedule-after schedule)))
                       (null (gethash (third id) (move-schedule-before schedule)))))
                 (:entry (unless checks (moves (move-schedule-entry schedule))))
                 (:before
                  (when (and checks (= id (caar ops)))
                    (s390x-entry-checks c core checks load id inline-encoder helper-backoff)
                    (moves (move-schedule-entry schedule)))
                  (let ((exit (gethash id exits))
                        (op (gethash id (machine-function-sites machine))))
                    ;; A stronger scalar proof can remove the last guard.
                    (when (and exit (not (and op (guarded-operation-p op))))
                      (let ((skip (gensym)))
                        (egcl.abi::s390-branch c 15 skip)
                        (egcl.abi::mark-label c exit)
                        (emit-frame-exit-s390x c homes (core-function-minimum core) id :before)
                        (egcl.abi::mark-label c skip))))
                  (moves (gethash id (move-schedule-before schedule))))
                 ((:distance :compare)
                  (let ((test (gethash id (move-schedule-comparisons schedule))))
                    (when test
                      (let* ((left (assigned-comparison-left test))
                             (right (assigned-comparison-right test))
                             ;; An exit test gives the limit its own failure.
                             (limit (if (consp bad-number)
                                        (prog1 (cdr bad-number) (setf bad-number (car bad-number)))
                                        bad-number))
                             (mask (assigned-comparison-fixnum-mask test))
                             (a (or (s390x-assigned-register left) 8))
                             (b (or (and (eq phase :compare) (s390x-assigned-register right)) 2)))
                        (when (and (eq phase :compare) (eq (first right) :immediate))
                          (moves (list (list (list :reg a) left)))
                          (when (and bad-number (not (logbitp 0 mask)))
                            (s390x-test-fixnum c a bad-number))
                          (egcl.abi::s390-ril c #xc2c a (* 2 (second right))) ; CGFI
                          (return-from shuffle t))
                        (moves (list (list (list :reg a) left) (list (list :reg b) right)))
                        (when bad-number
                          (unless (logbitp 0 mask) (s390x-test-fixnum c a bad-number))
                          (unless (logbitp 1 mask) (s390x-test-fixnum c b limit)))
                        (if (eq phase :distance)
                            (progn (egcl.abi::s390-rre c #xb909 b a)   ; SGR
                                   (egcl.abi::s390-ril c #xc2e b 8))  ; CLGFI
                            (egcl.abi::s390-rre c #xb920 a b))        ; CGR
                        (if (or (eq limit bad-number) (logbitp 1 mask)) t b)))))
                 (:save-poll
                  ;; Only register-to-slot stores before the helper address.
                  (moves (gethash id (move-schedule-poll-saves schedule))))
                 (:after-poll
                  (loop for (slot reg) in (gethash id (move-schedule-poll-saves schedule))
                        do (encode-assigned-move-s390x c homes load store reg slot)))
                 (:after (moves (gethash id (move-schedule-after schedule))))
                 (:stubs
                  (dolist (stub (nreverse guard-stubs))
                    (emit-guard-exit-s390x stub machine c load store inline-encoder exits helper-backoff))
                  (loop for (miss done site kind transfer undo failure count a b) in numeric-stubs
                        for saves = (gethash site (move-schedule-numeric-saves schedule)) do
                    ;; Invert the wrapped add/sub modulo 2^64. R8 still
                    ;; holds RHS, so the tag-miss path sees both originals.
                    (when (member kind '(:add :sub))
                      (egcl.abi::mark-label c undo)
                      (if count
                          (egcl.abi::s390-ril c #xc28 2 (* 2 (if (eq kind :add) (- count) count)))
                          (egcl.abi::s390-rre c (if (eq kind :add) #xb909 #xb908) 2 8)))
                    (egcl.abi::mark-label c miss)
                    (when count (moves (list (list '(:reg 8) (list :immediate count)))))
                    (moves saves)
                    (when a (moves `(((:reg 2) (:reg ,a)) ((:reg 8) ,(if (consp b) b (list :reg b))))))
                    ;; Keep both operands for an error report. The helper
                    ;; cannot collect, so the stack need not be traced.
                    (when failure
                      (egcl.abi::s390-aghi c egcl.abi::+s390-sp+ -16)
                      (egcl.abi::s390-stg c 2 0 egcl.abi::+s390-sp+)
                      (egcl.abi::s390-stg c 8 8 egcl.abi::+s390-sp+))
                    (egcl.abi::s390-lgr c 4 8)
                    (egcl.abi::s390-lgr c 3 2)
                    (egcl.abi::s390-lgr c 2 13)
                    (egcl.abi::s390-lghi c 5 (case kind (:add 0) (:sub 1) (:rational-product 5) (:ash-right 8)
                                                        (:branch-real-ge 6)
                                                        (t (egcl.abi::bit-operation-code kind))))
                    (egcl.abi::s390-call-helper c egcl.abi::+exec-arithmetic+)
                    (if failure
                        (let ((ok (gensym)))
                          (egcl.abi::s390-sil c #xe558 egcl.abi::+exec-pending+ 13 0)
                          (egcl.abi::s390-branch c 8 ok)
                          ;; The linked error function takes R2 and R3.
                          (egcl.abi::s390-lg c 2 0 egcl.abi::+s390-sp+)
                          (egcl.abi::s390-lg c 3 8 egcl.abi::+s390-sp+)
                          (egcl.abi::s390-aghi c egcl.abi::+s390-sp+ 16)
                          (egcl.abi::s390-branch c 15 failure)
                          (egcl.abi::mark-label c ok)
                          (egcl.abi::s390-aghi c egcl.abi::+s390-sp+ 16))
                        (progn (egcl.abi::s390-sil c #xe558 egcl.abi::+exec-pending+ 13 0)
                               (egcl.abi::s390-branch c 7 transfer)))
                    ;; The loads and the branch keep the condition code.
                    (when a (egcl.abi::s390-rre c #xb902 2 2)) ; LTGR
                    (loop for (slot reg) in saves do (encode-assigned-move-s390x c homes load store reg slot))
                    (egcl.abi::s390-branch c 15 done))
                  (when inline-encoder (funcall inline-encoder :stubs nil c load store))
                  (when osr-entries (funcall osr-entries c load store))
                  (loop for (label pairs target) in (move-schedule-stubs schedule) do
                    (egcl.abi::mark-label c label)
                    (moves pairs)
                    (egcl.abi::s390-branch c 15 target)))))))
      (egcl.abi::emit-baseline
       (cfg-definition cfg) (cfg-revision cfg) (core-function-arity core)
       (+ homes (assignment-spill-count plan)) ops
       (core-function-minimum core) (core-function-rest-p core)
       (machine-function-sites machine) #'encode nil #'shuffle (move-schedule-leaves schedule)))))

;;; The automatic tier's entry compiler (application.rs COMPILER-SLOT).
;;; s390x has no linked readers, aggregate lowerings or operand-specialized
;;; selection yet, so it compiles the assigned body as the helper tier
;;; does on this target. A body it cannot compile stays in T1.
#+egcl
(defun compile-linked-t2 (definition revision observations)
  (declare (ignore observations))
  (let ((core (linked-core definition revision)))
    (when core
      (handler-case
          (coerce (emit-assigned-s390x
                   (build-assigned-machine core definition revision :guard-fixnums :helper))
                  'simple-vector)
        (error () nil)))))
