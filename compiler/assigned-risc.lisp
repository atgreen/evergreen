;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Assigned-graph encoders shared by the AArch64 and ppc64le bridges.
;;; Load after assigned.lisp and the port's T1 templates, and before
;;; assigned-aarch64.lisp or assigned-ppc64le.lisp. They are written over
;;; the T2-TARGET registers and the T1 primitives of the loaded RISC-PORT
;;; (template-risc.lisp). The T2-TARGET's WORK, SCRATCH and OPERAND are
;;; the RISC-PORT's OBJ, IDX and TMP.
(in-package #:egcl.xc)

(defun risc-test-fixnum (c reg failure)
  (egcl.abi::r-test-bits c reg 1)
  (egcl.abi::r-branch c :ne failure))

(defun risc-branch (c label) (egcl.abi::r-branch c :al label))

(defun risc-check-length (c length fail)
  ;; Branch to FAIL unless OBJ holds a simple vector of at least LENGTH
  ;; elements.
  (let ((obj (egcl.abi::risc-port-obj egcl.abi::*risc*))
        (idx (egcl.abi::risc-port-idx egcl.abi::*risc*))
        (tmp (egcl.abi::risc-port-tmp egcl.abi::*risc*)))
    (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ fail)
    (egcl.abi::r-layout c obj egcl.abi::+heap-tag+)
    (egcl.abi::r-cmp-w-imm c idx egcl.abi::+simple-vector-layout+)
    (egcl.abi::r-branch c :ne fail)
    (egcl.abi::r-ld c idx obj (- 8 egcl.abi::+heap-tag+))
    (egcl.abi::r-load-constant c tmp (ash length 1))
    (egcl.abi::r-cmp c idx tmp)
    (egcl.abi::r-branch c :lo fail)))

(defun risc-compare (c phase a b)
  (if (eq phase :distance)
      ;; Unsigned, as the group branches expect.
      (progn (egcl.abi::r-sub c b b a)
             (egcl.abi::r-cmpl-imm c b 8))
      (egcl.abi::r-cmp-signed c a b)))

(defun encode-risc-leaf (target leaf context c homes load store)
  ;; Leaves clobber only WORK, SCRATCH, OPERAND, AUX, the far-home and
  ;; zero registers (X17, or r15 and r0) and the flags.
  (destructuring-bind (op args bad-list bad-arity bad-number) context
    (let ((inputs (assigned-leaf-inputs leaf)) (dst (assigned-leaf-output leaf))
          (work (t2-target-work target)) (scratch (t2-target-scratch target)))
      (flet ((input (reg src)
               (assigned-move target c homes load store (list :reg reg) src)))
        (when inputs (input work (first inputs)))
        (ecase op
          (:nil (egcl.abi::r-load-nil c work))
          ((:symbol :string :literal)
           (let ((r (or (assigned-register target dst) work)))
             (egcl.abi::r-root-load c r (ecase op (:symbol 2) (:string 9) (:literal 10))
                                    (second args)))
           (when (assigned-register target dst) (return-from encode-risc-leaf)))
          (:character
           (egcl.abi::r-load-constant c work (logior (ash (second args) 4)
                                                     egcl.abi::+character-tag+)))
          ((:car :cdr :require-cons)
           (egcl.abi::risc-check-tag c egcl.abi::+list-tag+
                                    (egcl.abi::unary-failure-label c work (third args) bad-list))
           (if (eq op :require-cons)
               (progn (egcl.abi::r-compare-nil c work) (egcl.abi::r-branch c :eq bad-arity))
               (egcl.abi::r-ld c work work (- (if (eq op :car) egcl.abi::+car-offset+
                                                  egcl.abi::+cdr-offset+)
                                              egcl.abi::+list-tag+))))
          ((:check-end :branch-nil)
           (egcl.abi::r-compare-nil c work)
           (if (eq op :branch-nil) (egcl.abi::r-branch c :eq (second args))
               (egcl.abi::r-branch c :ne bad-arity)))
          (:tag-test
           (egcl.abi::risc-tag-test c (fourth args) (lambda () (input work (second inputs)))))
          (:fixnum-test (egcl.abi::risc-fixnum-test c (fourth args) (fifth args)
                                                   (lambda () (input work (second inputs)))))
          (:char-code
           (egcl.abi::risc-char-code c (egcl.abi::unary-failure-label c work (third args) bad-list)))
          (:code-char
           (egcl.abi::risc-code-char c (egcl.abi::unary-failure-label c work (third args) bad-list)))
          ((:single-bits :bits-single) (egcl.abi::risc-single-cast c op bad-list))
          (:try-ash
           (input scratch (second inputs))
           (funcall (egcl.abi::risc-port-try-ash egcl.abi::*risc*) c
                    (assigned-leaf-interval-proof leaf)))
          ((:logand :ash-right)
           (input scratch (second inputs))
           (risc-test-fixnum c work bad-number)
           (risc-test-fixnum c scratch bad-number)
           (if (eq op :logand)
               (egcl.abi::r-and c work work scratch)
               (progn
                 ;; A negative or oversized count takes the slow path.
                 (egcl.abi::r-cmpl-imm c scratch 124)
                 (egcl.abi::r-branch c :hi bad-number)
                 (egcl.abi::r-lsr c scratch scratch 1)
                 (egcl.abi::r-asr-reg c work work scratch)
                 (egcl.abi::r-and-imm c work work :not-1))))
          ((:complex-real :complex-imag :double-low :double-high)
           (let ((double (member op '(:double-low :double-high))))
             (egcl.abi::risc-check-tag c egcl.abi::+heap-tag+ bad-list)
             (egcl.abi::r-layout c work egcl.abi::+heap-tag+)
             (egcl.abi::r-cmp-w-imm c scratch (if double egcl.abi::+double-layout+
                                                  egcl.abi::+complex-layout+))
             (egcl.abi::r-branch c :ne bad-list)
             (if double
                 (progn
                   ;; The binary64 word is little-endian: low half first.
                   (egcl.abi::r-ld-w c work work (- (if (eq op :double-low) 8 12)
                                                    egcl.abi::+heap-tag+))
                   (egcl.abi::r-lsl c work work 1))
                 (egcl.abi::r-ld c work work (- (if (eq op :complex-real) 8 16)
                                                egcl.abi::+heap-tag+))))))
        (when dst (assigned-move target c homes load store dst (list :reg work)))))))

(defun encode-risc-single (target machine choice c homes load store bad-number)
  ;; Unboxed singles live in FP registers 2-31. A tagged single keeps
  ;; its bits in the high word and the immediate tag in the entire low
  ;; word. The port's SINGLE-LOAD and SINGLE-ARITHMETIC pass the bits
  ;; through OPERAND.
  (multiple-value-bind (inputs dst) (single-locations machine choice)
    (let* ((op (instruction-op (machine-op-source (single-placement-op choice))))
           (output (single-placement-result choice))
           (r (or output 0))
           (work (t2-target-work target)) (operand (t2-target-operand target)))
      (flet ((input (i)
               (let ((reg (nth i (single-placement-inputs choice))))
                 (when (logbitp i (single-placement-loads choice))
                   (assigned-move target c homes load store (list :reg work) (nth i inputs))
                   (egcl.abi::r-cmp-w-imm c work egcl.abi::+single-tag+)
                   (egcl.abi::r-branch c :ne bad-number)
                   (egcl.abi::r-lsr c operand work 32)
                   (funcall (t2-target-single-load target) c reg))
                 reg)))
        (let ((a (input 0)) (b (input 1)) (number (gensym)))
          ;; Only further ADD/MUL operations consume the raw register.
          ;; Canonicalize each tagged result, including recovery copies.
          (funcall (t2-target-single-arithmetic target) c op r a b bad-number number)
          (egcl.abi::r-load-constant c operand #x7fc00000)  ; canonical NaN
          (egcl.abi::mark-label c number)
          (egcl.abi::r-lsl c work operand 32)
          (egcl.abi::r-insert-low c work egcl.abi::+single-tag+)
          (assigned-move target c homes load store dst (list :reg work))
          t)))))

(defun encode-risc-numeric (e id c load store bad-number fast)
  ;; A fixnum :ADD or :SUB leaf with a noncollecting helper for a tag
  ;; miss or overflow, which returns a bignum instead of failing. FAST
  ;; (c kind leaf miss move) loads the operands into WORK and SCRATCH,
  ;; leaves the fixnum result in WORK or branches toward MISS, and
  ;; returns the stub's entry (c), which marks MISS with both original
  ;; operands in WORK and SCRATCH. Return the stub for
  ;; EMIT-RISC-NUMERIC-STUB.
  (destructuring-bind (kind overflow transfer failure) bad-number
    (declare (ignore overflow))
    (let* ((leaf (gethash id (move-schedule-leaves (emission-schedule e))))
           (work (t2-target-work (emission-target e)))
           (done (gensym))
           (entry (funcall fast c kind leaf (gensym)
                           (lambda (dst src) (emission-moves e c load store (list (list dst src)))))))
      (egcl.abi::mark-label c done)
      (emission-moves e c load store (list (list (assigned-leaf-output leaf) (list :reg work))))
      (list entry done id kind transfer failure))))

(defun emit-risc-numeric-stub (e c load store stub)
  (destructuring-bind (entry done site kind transfer failure) stub
    (let* ((target (emission-target e))
           (work (t2-target-work target)) (scratch (t2-target-scratch target))
           (saves (gethash site (move-schedule-numeric-saves (emission-schedule e)))))
      (funcall entry c)
      (emission-moves e c load store saves)
      ;; Noncollecting arithmetic(exec, lhs, rhs, op). The host helper
      ;; clobbers its inputs, so a failure edge keeps them below SP for
      ;; the Lisp call, which takes them in OBJ and ARG.
      (when failure (egcl.abi::r-push-pair c work scratch))
      (egcl.abi::risc-arithmetic-call c (if (eq kind :add) 0 1) scratch)
      (if failure
          (let ((ok (gensym)) (operand (t2-target-operand target)))
            (egcl.abi::r-ld c operand (egcl.abi::risc-port-exec egcl.abi::*risc*)
                            egcl.abi::+exec-pending+)
            (egcl.abi::r-cbz c operand ok)
            (egcl.abi::r-pop-pair c work (egcl.abi::risc-port-arg egcl.abi::*risc*))
            (egcl.abi::r-branch c :al failure)
            (egcl.abi::mark-label c ok)
            (egcl.abi::r-drop-pair c))
          (egcl.abi::risc-pending c transfer))
      (emission-moves e c load store (loop for (slot reg) in saves collect (list reg slot)))
      (egcl.abi::r-branch c :al done))))
