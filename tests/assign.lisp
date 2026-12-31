;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

;; These fixtures pin helper selection for given samples. Guessing at
;; unsampled sites is checked explicitly where it is bound to T.
(setf *speculate-unsampled* nil)
(load "../tests/pressure.lisp")

;; An empty jump can be bypassed, but never skip an edge shuffle.
(dolist (move '(nil :before :after))
  (let ((schedule (make-move-schedule))
        (ops (copy-tree '((1 :branch-eq 0 1 a) (2 :jump b) (3 :label a)
                          (4 :jump b) (5 :label b) (6 :jump done)
                          (7 :label done) (8 :return 0)))))
    (when move
      (setf (gethash 4 (if (eq move :before) (move-schedule-before schedule)
                           (move-schedule-after schedule)))
            '(((:slot 1) (:reg 6)))))
    (x64-thread-jumps ops schedule)
    (assert (eq (fifth (first ops)) (if move 'a 'done)))
    (assert (eq (third (second ops)) 'done))
    (assert (equal (third ops) '(3 :label a)))))

;; A captured value stays live across the poll. A terminal THROW
;; has no continuation and establishes no landing in the caller.
(dolist (op '(:rational-product :integer-product :real-compare :rational-divide))
  (let* ((ops `((1 :environment 1) (2 ,op 2 0 0) (3 :poll)
                (4 :save-values 2) (5 :throw 1) (6 :return)))
         (m (build-assigned-machine (test-core 1 3 ops) 1 1 :target :x64))
         (total (+ 3 (assignment-spill-count (machine-function-assignment m))))
         (roots (x64-return-roots m ops total nil)))
    (assert (= 2 (logcount (gethash 3 roots))))))

;; A choice flag is a home number, even when it looks like step zero.
;; A result needed for boxing or a later RHS must retain its register.
(let* ((a '(:add (:home 1) (:home 2)))
       (chain (list (list :choice 0 a a) '(:sub 0 (:home 2)) '(:add 1 1))))
  (assert (equalp #(0 0 0) (x64-double-registers chain '(2))))
  (assert (equalp #(0 1 1) (x64-double-registers chain '(0 2))))
  (assert (equalp #(0 0 2) (x64-double-registers chain '(1 2))))
  (assert (equalp #(0 1 1) (x64-double-registers
                            (list a '(:add 0 (:home 1)) '(:sub 1 0)) '(2)))))

;; A modular chain must have no observable intermediate. Test the
;; selector separately from register assignment and the entry fast path.
(flet ((sites (&key poll escape unknown (mask 255) (op :add))
         (let* ((ops (append (unless unknown '((1 :constant 0 4294967295)))
                             `((2 :constant 1 4294967293) (3 :constant 2 ,mask)
                               (4 :rational-product 3 0 1))
                             (when poll '((5 :poll)))
                             `((6 ,op 4 3 1) (7 :logand 5 2 4)
                               (8 :return 5 ,@(when escape (list escape))))))
                (cfg (build-loop-ssa (test-core 1 6 ops) 1 1)))
           (masked-arithmetic-sites cfg (analyze-ranges cfg)))))
  (let ((plan (sites :op :sub)))
    (assert (= 3 (hash-table-count plan)))
    (assert (loop for op being the hash-values of plan
                  thereis (eq (machine-op-opcode op) :low-product))))
  (assert (null (sites :poll t)))
  (assert (null (sites :escape 3)))
  (assert (null (sites :escape 4)))
  (assert (null (sites :unknown t)))
  (assert (null (sites :mask -1))))

;; All incoming products must be proven integers. A poll or another
;; consumer of a full product must prevent wrapping on either edge.
(flet ((join (&key poll escape unknown (mask 255) (right :rational-product))
         (let* ((ops (append '((1 :constant 1 4294967295) (2 :constant 2 4294967293))
                             (unless unknown '((3 :constant 3 4294967291)))
                             `((4 :constant 4 ,mask) (5 :branch-nil 0 no)
                               (6 :rational-product 5 1 2 1) (7 :copy 6 5))
                             (when poll '((8 :poll)))
                             `((9 :jump done) (10 :label no) (11 ,right 5 1 3 1)
                               (12 :copy 6 5) (13 :label done) (14 :add 7 6 2)
                               (15 :logand 8 4 7) (16 :return 8 ,@(when escape (list escape))))))
                (cfg (build-loop-ssa (test-core 4 9 ops) 1 1)))
           (masked-arithmetic-sites cfg (analyze-ranges cfg) t))))
  (assert (= 4 (hash-table-count (join))))
  (assert (null (join :poll t)))
  (assert (null (join :escape 5)))
  (assert (null (join :escape 6)))
  (assert (null (join :unknown t)))
  (assert (null (join :mask -1)))
  (assert (null (join :right :add))))

;; The value passed down the copy chain is overwritten before use.
;; A discarded checked sum, on the other hand, can still overflow.
(flet ((compile-ops (ops)
         (let ((m (build-assigned-machine (test-core 2 5 ops) 1 1
                                          :target :x64 :guard-fixnums t)))
           (emit-assigned-x64 m)
           m)))
  (let ((m (compile-ops '((1 :copy 2 0) (2 :copy 3 2) (3 :copy 4 3)
                          (4 :constant 4 7) (5 :return 4)))))
    ;; Stack emission sees the same pruned sites with no operands.
    (assert (plusp (length (emit-selected-stack m))))
    (dolist (id '(1 2 3))
      (let ((op (live-site m id)))
        (assert (and (eq :dead (machine-op-opcode op))
                     (not (machine-op-inputs op)) (not (machine-op-outputs op)))))))
  (let ((m (compile-ops '((1 :copy 2 0) (2 :add 3 2 1) (3 :return 0)))))
    (assert (eq :copy (machine-op-opcode (live-site m 1))))
    (assert (eq :guard-add (machine-op-opcode (live-site m 2)))))
  (dolist (read '((1 :car 2 0) (1 :cdr 2 0) (1 :svref 2 0 1)))
    (let* ((m (compile-ops (list read '(2 :return 0))))
           (op (live-site m 1)))
      (assert (and (eq :leaf (machine-op-opcode op))
                   (machine-op-inputs op) (null (machine-op-outputs op))))
      (assert (null (assigned-leaf-output (gethash 1 (move-schedule-leaves
                                                     (schedule-assignment m)))))))))

;; Keep the original result live at the join. The second expression
;; reverses ADD operands and consumes a copy of the original argument.
(flet ((selected (ops id &optional (guards t))
         (let ((machine (build-assigned-machine (test-core 3 7 ops) 1 1
                                                :target :x64 :guard-fixnums guards)))
           (emit-assigned-x64 machine)
           (machine-op-opcode (live-site machine id)))))
  (assert (eq :copy (selected '((1 :add 3 0 1) (2 :branch-nil 2 left)
                                (3 :copy 4 0) (4 :jump end) (5 :label left)
                                (6 :copy 4 1) (7 :label end) (8 :copy 5 0)
                                (9 :add 6 1 5) (10 :return 3 4 6)) 9)))
  (dolist (op '(:char :schar))
    (assert (eq :leaf (selected `((1 ,op 3 0 1 0) (2 :return 0 1 2 3)) 1))))
  (assert (eq :guard-sub (selected '((1 :sub 3 0 1) (2 :sub 4 1 0) (3 :return 3 4)) 2)))
  (assert (eq :copy (selected '((1 :sub 3 0 1) (2 :call 4 0 2)
                                (3 :sub 5 0 1) (4 :return 3 4 5)) 3)))
  ;; A generic arithmetic slow path can return a boxed number, so its
  ;; result cannot prove a later guard or suppress a floating trap.
  (assert (not (eq :copy (selected '((1 :add 3 0 1) (2 :add 4 0 1)
                                     (3 :return 3 4)) 2 nil))))
  (assert (not (eq :copy (selected '((1 :svref 3 0 1) (2 :call 4 0 0)
                                     (3 :svref 5 0 1) (4 :return 3 4 5)) 3))))
  (assert (eq :copy (selected '((1 :svref 3 0 1) (2 :branch-nil 2 left)
                                (3 :copy 4 0) (4 :jump end) (5 :label left)
                                (6 :copy 4 1) (7 :label end)
                                (8 :svref 5 0 1) (9 :return 3 4 5)) 8)))
  ;; Even a store through a different parameter on just one incoming
  ;; path may alias the earlier access. A poll can run arbitrary code.
  (assert (not (eq :copy (selected '((1 :svref 3 0 1) (2 :branch-nil 2 end)
                                     (3 :svstore 4 2 1 3) (4 :label end)
                                     (5 :svref 5 0 1) (6 :return 3 5)) 5))))
  (assert (not (eq :copy (selected '((1 :svref 3 0 1) (2 :poll)
                                     (3 :svref 5 0 1) (4 :return 3 5)) 3))))
  (assert (eq :guard-add (selected '((1 :branch-nil 2 left) (2 :add 3 0 1)
                                     (3 :jump end) (4 :label left) (5 :copy 3 0)
                                     (6 :label end) (7 :add 4 0 1) (8 :return 3 4)) 7)))
  (assert (eq :guard-add (selected '((1 :add 3 0 1) (2 :copy 0 2)
                                     (3 :add 4 0 1) (4 :return 3 4)) 3))))

;; Reloading argument 0 from RSI and argument 1 from RDI is a swap.
;; Argument 2 repeats the original RSI, while argument 3 needs its home.
(let* ((prefix '(((:reg 7) (:slot 0)) ((:reg 6) (:slot 1))
                 ((:reg 2) (:slot 0)) ((:reg 1) (:slot 3))))
       (stores '(((:slot 0) (:reg 6)) ((:slot 1) (:reg 7))))
       (state (make-hash-table :test #'equal)))
  (setf (gethash '(:reg 6) state) :a (gethash '(:reg 7) state) :b
        (gethash '(:slot 3) state) :c)
  (replay-shuffle state stores)
  (let ((moves (x64-call-prefix prefix stores)))
    (assert (= 1 (count :slot moves :key #'caadr)))
    (replay-shuffle state moves)
    (assert (equal '(:a :b :a :c)
                   (loop for (dst) in prefix collect (gethash dst state)))))
  (multiple-value-bind (moves valid) (x64-call-prefix '(((:reg 6) (:slot 0))) stores)
    (assert (and valid (null moves))))
  (let ((clobber (append stores '(((:reg 6) (:slot 3))))))
    (assert (null (nth-value 1 (x64-call-prefix prefix clobber))))))

;; A register argument that dies at its call is produced in its argument
;; register: no home store and no prefix move. Keep a value needed after
;; the call in a traced stack slot, where the prefix loads it.
(dolist (live '(nil t))
  (let* ((ops `((1 :constant 1 9) (2 :call 2 0 0 1) (3 :return 2 ,@(when live '(1)))))
         (m (build-assigned-machine (test-core 1 3 ops) 1 1 :target :x64))
         (plan (machine-function-assignment m))
         (schedule (schedule-assignment m))
         (total (+ 3 (assignment-spill-count plan)))
         (roots (x64-return-roots m ops total nil))
         (prefix (fixed-transfer-prefix (gethash 2 (assignment-fixed plan)))))
    (if live
        (destructuring-bind ((dst src)) prefix
          (assert (equal dst '(:reg 6)))
          (assert (member (first src) '(:slot :spill)))
          (assert (= (gethash 2 roots) (ash 1 (assigned-slot src 3)))))
        (assert (and (null prefix) (zerop (gethash 2 roots)))))
    (assert (null (gethash 1 (x64-call-prefixes m schedule ops roots nil))))
    (assert (null (gethash 1 (x64-call-prefixes m schedule ops roots '(2)))))
    (assert (null (gethash 1 (x64-call-prefixes m schedule ops (make-hash-table) nil))))))

;; Release bodies let a call result go straight to its assigned location.
;; A result used twice gets a register. Without the binding it is
;; committed to its home, as the call template does.
(dolist (free '(nil t))
  (let* ((ops '((1 :call 2 0 0) (2 :cons 3 2 2) (3 :return 3 2)))
         (m (let ((*unpin-call-results* free))
              (build-assigned-machine (test-core 1 4 ops) 962 1 :target :x64)))
         (result (first (fixed-transfer-result
                         (gethash 1 (assignment-fixed (machine-function-assignment m)))))))
    (assert (eq (first result) (if free :reg :slot)))
    (emit-assigned-x64 m)))

;; A copy whose source dies there joins the source's allocation family,
;; so both get one register. A source that stays live does not.
(dolist (live '(nil t))
  (let* ((ops `((1 :car 2 0 0) (2 :copy 3 2) (3 :cons 4 3 ,(if live 2 0)) (4 :return 4)))
         (m (build-assigned-machine (test-core 1 5 ops) 963 1 :target :x64))
         (src (first (machine-op-outputs (live-site m 1))))
         (dst (first (machine-op-outputs (live-site m 2))))
         (family (find-if (lambda (ranges) (find src ranges :key #'live-interval-name))
                          (allocation-families m))))
    (assert (eq (not live) (not (null (find dst family :key #'live-interval-name)))))
    (emit-assigned-x64 m)))

;; A wrapper must supply exactly the NIL default and the original
;; arguments. Even a single changed operand invalidates this shortcut.
(let* ((ops '((1 :constant 4 3) (2 :branch-eq 4 3 supplied) (3 :nil 5)
              (4 :copy 2 5) (5 :label supplied) (6 :call 6 21 1)
              (7 :copy 7 6) (8 :copy 8 0) (9 :copy 9 1)
              (10 :save-invoke nil 7 8 9 2) (11 :return-saved)))
       (reader (test-core 1 2 '((1 :structure 1 (:read 1 ((9 nil))) 0) (2 :return 1)))))
  (flet ((match (body &optional excluded)
           (let ((core (test-core 4 10 body)))
             (setf (core-function-minimum core) 2 (core-function-notinline core) excluded)
             (x64-reader-forwarder core
               (lambda (id revision kind)
                 (assert (and (= id 22) (= revision 1) (eq kind :structure)))
                 reader)))))
    (assert (equal '(21 9 1) (match ops)))
    (assert (null (match ops '(6))))
    (dolist (change '((3 :constant 5 1) (6 :call 6 21 0) (8 :copy 8 1)
                      (10 :save-invoke nil 7 9 8 2) (11 :return 2)))
      (assert (null (match (substitute change (first change) ops :key #'first)))))))

;; A writer hit has only one primary result. Preserve argument order,
;; typed and raw slot checks, and every additional operation on misses.
(let* ((desc '(:write 1 ((21 nil))))
       (ops `((1 :structure 2 ,desc 1 0) (2 :return 2))))
  (assert (equal desc (x64-writer-descriptor (test-core 2 3 ops))))
  (assert (equal desc (x64-writer-descriptor
                       (test-core 2 4 `((1 :copy 2 1) (2 :structure 3 ,desc 2 0) (3 :return 3))))))
  (assert (null (x64-writer-descriptor
                 (test-core 2 4 `((1 :copy 2 0) (2 :structure 3 ,desc 2 0) (3 :return 3))))))
  (dolist (bad '((:write 1 ((21 :read-only))) (:write 1 ((21 (0 10))))
                 (:write 1 ((21 (:field 1 :double)))) (:write 1 ((21 nil) (22 nil)))
                 (:write -1 ((21 nil))) (:read 1 ((21 nil)))))
    (assert (null (x64-writer-descriptor
                   (test-core 2 3 `((1 :structure 2 ,bad 1 0) (2 :return 2)))))))
  (dolist (bad (list `((1 :structure 2 ,desc 0 1) (2 :return 2))
                     `((1 :structure 2 ,desc 1 0) (2 :return 1))
                     `((1 :structure 2 ,desc 1 0) (2 :poll) (3 :return 2))))
    (assert (null (x64-writer-descriptor (test-core 2 3 bad))))))

(let ((ops (quote ((1 :symbol 1 9) (2 :structure 2 (:test nil ((21 nil))) 0 1)
                    (3 :return 2)))))
  (assert (equal (quote (:test 9 ((21 nil))))
                 (x64-predicate-descriptor (test-core 1 3 ops))))
  (dolist (bad (quote (((1 :symbol 1 9) (2 :structure 2 (:test nil ((21 nil) (22 nil))) 0 1)
                        (3 :return 2))
                       ((1 :symbol 1 9) (2 :structure 2 (:test nil ((21 nil))) 1 0) (3 :return 2))
                       ((1 :symbol 1 9) (2 :structure 2 (:test nil ((21 nil))) 0 1) (3 :return 1))
                       ((1 :symbol 0 9) (2 :structure 2 (:test nil ((21 nil))) 0 0) (3 :return 2)))))
    (assert (null (x64-predicate-descriptor (test-core 1 3 bad))))))

;; A nonmatching reader must emit nothing before the ordinary call.
(dolist (ops '(((1 :structure 1 (:read 0 ((7 :double))) 0) (2 :return 1))
               ((1 :structure 1 (:read 0 ((7 nil) (8 nil))) 0) (2 :return 1))
               ((1 :structure 1 (:read 0 ((7 nil))) 0) (2 :return 0))
               ((1 :structure 1 (:read 0 ((7 nil))) 0) (2 :return 1 0))
               ((1 :structure 1 (:read 0 ((7 nil))) 0) (2 :poll) (3 :return 1))))
  (let ((c (egcl.abi::make-body-code)))
    (assert (null (x64-linked-reader c 1 (instance-reader-descriptor (test-core 1 2 ops)))))
    (assert (zerop (egcl.abi::pc c)))))

;; The field's declared interval constrains a successful write, not
;; its input. Only a prior range proof can remove the first check.
(dolist (high '(255 127))
  (let* ((core (test-core 2 6
                 `((1 :constant 2 255) (2 :logand 3 0 2)
                   (3 :field-inline 4 (0 (:write 1 ((7 (0 ,high))))) 3 1)
                   (4 :field-inline 5 (0 (:write 1 ((7 (0 ,high))))) 4 1)
                   (5 :return 5))))
         (m (build-assigned-machine core 1 1 :target :x64)))
    (assert (eq (machine-op-interval-proof (live-site m 3)) (if (= high 255) :range :tag)))
    (assert (eq (machine-op-interval-proof (live-site m 4)) :range))
    (emit-assigned-x64 m :helper-backoff t)))

;; A sampled add can publish a fixnum only on the guarded path.
;; Keep the input test if the numeric helper could return a bignum.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (hits '(0 400))
    (let* ((core (test-core 3 6
                   `((1 :add 3 0 1) (2 :copy 4 3)
                     (3 :field-inline 5 (0 (:write 1 ((7 (,+fix-low+ ,+fix-high+))))) 4 2)
                     (4 :return 5))))
           (m (build-helper-machine core (vector 1 hits 400 0 0 0)))
           (store (live-site m 3)))
      (assert (eq :guard-field (machine-op-opcode store)))
      (assert (eql (if (zerop hits) 0 1) (machine-op-fixnum-mask store)))
      (emit-assigned-x64 m :helper-backoff t))))

;; Size checks follow the same immutable argument as a shared
;; layout proof. A different argument cannot increase its minimum.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (variant '(nil :copy :other :conflict))
    (let* ((ops `((1 :field-inline 3 (0 (:write 3 ((7 (0 255))))) 2 0)
                  (2 :copy 4 ,(if (eq variant :other) 1 0))
                  (3 :field-inline 5 (1 (:write 128 ((,(if (eq variant :conflict) 8 7) (0 255)))))
                     2 ,(if variant 4 0))
                  (4 :return 5)))
           (m (build-assigned-machine (test-core 3 6 ops) 1 1)))
      (multiple-value-bind (sites layouts sizes) (x64-linked-reader-plan m nil)
        (declare (ignore sites))
        (if (member variant '(:other :conflict))
            (assert (null sizes))
            (progn
              (assert (equal layouts '((0 . 7))))
              (assert (equal sizes '((0 . 130))))
              (emit-assigned-x64 m :reader-layouts layouts :reader-sizes sizes :helper-backoff t)))))))

;; Reader proofs follow the entry SSA name through copies. Distinct
;; arguments, a reassigned input or conflicting layouts cannot share one.
(flet ((proofs (ops &optional excluded imports minimum)
         (let ((core (test-core (if minimum 3 2) 6 ops)))
           (setf (core-function-notinline core) excluded
                 (core-function-minimum core) minimum)
           (nth-value 1
             (x64-linked-reader-plan
              (build-assigned-machine core 1 1)
              (lambda (definition revision kind)
                (assert (and (= revision 1) (eq kind :structure)))
                (test-core 1 2 `((1 :structure 1 (:read 0 ((,definition nil))) 0)
                                 (2 :return 1)))) imports)))))
  (let ((optional '((1 :constant 3 2) (2 :branch-eq 3 2 done)
                    (3 :nil 4) (4 :copy 1 4) (5 :label done)
                    (6 :call 3 6 1) (7 :call 4 6 1) (8 :return 3 4))))
    (assert (equal '((1 . 7)) (proofs optional nil nil 1)))
    (assert (null (proofs (cons '(1 :constant 3 1) (cdr optional)) nil nil 1)))
    (assert (null (proofs (list* (first optional) '(2 :branch-eq 3 0 done)
                                 (cddr optional)) nil nil 1))))
  (let ((same '((1 :copy 2 0) (2 :call 3 6 0) (3 :poll)
                (4 :call 4 6 2) (5 :return 3 4))))
    (assert (equal '((0 . 7)) (proofs same)))
    (assert (equal '((0 . 7))
                   (proofs '((1 :environment 2) (2 :call 3 6 0)
                             (3 :call 4 6 0) (4 :return 2 3 4)))))
    (assert (equal '((0 . 7)) (proofs same nil nil 1)))
    (assert (null (proofs same nil nil 0)))
    (assert (equal '((0 . 3)) (proofs same nil #(0 0 0 0 0 0 3))))
    (assert (null (proofs same nil #(0 0 0 0 0 0 0))))
    (assert (null (proofs same nil #(7))))
    (assert (null (proofs same '(4)))))
  (assert (null (proofs '((1 :call 3 6 0) (2 :copy 0 1) (3 :call 4 6 0) (4 :return 3 4)))))
  (assert (null (proofs '((1 :call 3 6 0) (2 :call 4 6 0) (3 :call 5 7 0) (4 :return 3 4 5))))))

(dolist (case '((7 1 #x44 #x8d #x5f #xff) (12 1 #x45 #x8d #x5c #x24 #xff)
                (13 5 #x45 #x8d #x5d #xfb) (12 5 #x45 #x8d #x5c #x24 #xfb)))
  (let ((c (egcl.abi::make-body-code)))
    (x64-test-pointer-tag c (first case) (second case))
    (assert (equalp (subseq (egcl.abi::body-code-bytes c) 0 (egcl.abi::pc c))
                    (concatenate 'vector (cddr case) '(#x41 #xf6 #xc3 #x0f))))))

;; Scheduled copies use the same frame encoder as ordinary home moves.
(flet ((encode (dst src)
         (let ((c (egcl.abi::make-body-code)))
           (encode-assigned-move c 15
             (lambda (reg slot) (egcl.abi::emit-home-operand c #x8b reg slot 17))
             (lambda (slot reg) (egcl.abi::emit-home-operand c #x89 reg slot 17))
             dst src)
           (subseq (egcl.abi::body-code-bytes c) 0 (egcl.abi::pc c)))))
  (assert (equalp (encode '(:reg 9) '(:slot 0)) #(#x4c #x8b #x4d #xf8)))
  (assert (equalp (encode '(:spill 0) '(:reg 2)) #(#x48 #x89 #x55 #x80)))
  (assert (equalp (encode '(:reg 9) '(:spill 1)) #(#x4c #x8b #x8d #x78 #xff #xff #xff)))
  (assert (nth-value 1 (ignore-errors (encode '(:reg 9) '(:spill 2)))))
  (assert (equalp (encode '(:spill 0) '(:slot 0))
                  #(#x48 #x8b #x45 #xf8 #x48 #x89 #x45 #x80))))

;; The shortest encoding reaches exactly 126 preceding body bytes.
;; Label offset zero is valid. Larger bodies keep the original fixup.
(dolist (cc '(#x85 #x8c))
  (dolist (length '(1 125 126 127 256))
    (let ((c (egcl.abi::make-body-code)))
      (egcl.abi::mark-label c 'body)
      (dotimes (i length) (egcl.abi::octets c #x90))
      (egcl.abi::emit-loop-backedge c cc 'body)
      (let ((branch (subseq (egcl.abi::body-code-bytes c) length (egcl.abi::pc c)))
            (fixups (egcl.abi::body-code-fixups c)))
        (if (<= length 126)
            (progn (assert (null fixups))
                   (assert (equalp branch (vector (- cc 16) (- 254 length)))))
            (progn (assert (equal fixups (list (list (+ length 2) 0 'body))))
                   (assert (equalp branch (vector 15 cc 0 0 0 0)))))))))

;; Exercise both opcode register banks and both sides of each tagged
;; immediate boundary. Derive the payload independently with host bignums.
(dolist (r '(2 10))
  (dolist (value '(-4611686018427387904 -1073741825 -1073741824 -1
                   0 128 1073741824 2147483647 2147483648 4611686018427387903))
    (let* ((c (egcl.abi::make-body-code))
           (bits (* 2 value))
           (prefix (cond ((typep bits '(unsigned-byte 32))
                          (if (= r 2) '(#xba) '(#x41 #xba)))
                         ((typep bits '(signed-byte 32))
                          (list (if (= r 2) #x48 #x49) #xc7 #xc2))
                         (t (list (if (= r 2) #x48 #x49) #xba))))
           (width (if (<= (- (ash 1 31)) bits (1- (ash 1 32))) 4 8)))
      (x64-load-fixnum c r value)
      (assert (equalp (subseq (egcl.abi::body-code-bytes c) 0 (egcl.abi::pc c))
                      (concatenate 'vector prefix
                                   (loop for i below width collect (ldb (byte 8 (* i 8)) bits))))))))

;; Check every cursor position against the original half-open list
;; search, including backward jumps, holes and both outer boundaries.
(dolist (n '(8 9 31))
  (let* ((name (ssa-name 0 :test nil nil))
         (plan (make-assignment :fragments (make-hash-table)))
         (parts (loop for i below n for start = (* 3 i)
                      collect (make-fragment :name name :start start :end (+ start 2)))))
    (setf (gethash name (assignment-fragments plan)) parts)
    (index-fragments plan name parts)
    (assert (eq (not (assignment-indexes plan)) (= n 8)))
    (loop for f in parts do
      (loop for p from -1 to (* 3 n) do
        (assert (eq f (fragment-at plan name (fragment-start f))))
        (let ((expected (loop for part in parts
                              when (<= (fragment-start part) p (1- (fragment-end part)))
                                return part)))
          (if expected (assert (eq expected (fragment-at plan name p)))
              (assert (handler-case (progn (fragment-at plan name p) nil)
                        (error () t)))))))))

;; A value crossing every call has a long, repeatedly split lifetime.
;; Allocate the very same SSA names twice, disabling index construction
;; only on the reference pass. Compare the complete plans (including
;; recovery recipes), move schedules, and x64 object with all its maps.
(let* ((core (make-core-function
              :arity 2 :homes 2
              :operations (append (loop for i from 1 to 32 collect (list i :call 0 0 0))
                                  '((33 :return 0 1)))))
       (machine (build-assigned-machine core 937 1 :target :x64))
       (plan (machine-function-assignment machine))
       (moves (schedule-assignment machine))
       (bytes (emit-assigned-x64 machine)))
  (assert (plusp (hash-table-count (assignment-indexes plan))))
  (sb-int:encapsulate 'index-fragments 'linear-control
                      (lambda (&rest args) (declare (ignore args)) nil))
  (unwind-protect
       (let ((linear (assign-machine machine)))
         (assert (null (assignment-indexes linear)))
         (setf (assignment-indexes plan) nil
               (machine-function-assignment machine) linear)
         (assert (equalp plan linear))
         (assert (equalp moves (schedule-assignment machine)))
         (assert (equalp bytes (emit-assigned-x64 machine))))
    (sb-int:unencapsulate 'index-fragments 'linear-control)))

(flet ((branches (high result)
         (let* ((core (test-core 1 3
                                 `((1 :symbol 1 0)
                                   (2 :fixnum-test 2 0 1 -4611686018427387904 ,high)
                                   (3 :branch-nil 2 miss)
                                   (4 :return ,result)
                                   (5 :label miss) (6 :return 0))))
                (machine (build-assigned-machine core 938 1 :target :x64)))
           (x64-predicate-branches (machine-function-cfg machine)
                                 (schedule-assignment machine)))))
  ;; A bounded interval still needs a range comparison. Returning the
  ;; predicate or its truth input keeps the corresponding value live.
  (assert (equal (cdr (gethash 3 (branches 42 0))) '(-4611686018427387904 42)))
  (assert (null (branches 4611686018427387903 2)))
  (let ((both (branches 4611686018427387903 0))
        (keep-truth (branches 4611686018427387903 1)))
    (assert (eq :omit (gethash 1 both)))
    (assert (eq :omit (gethash 2 both)))
    (assert (gethash 3 both))
    (assert (not (and keep-truth (gethash 1 keep-truth))))))

(flet ((tag-branches (kind truth result)
         (let* ((core (test-core 1 3
                                 `((1 ,@truth) (2 :tag-test 2 0 1 ,kind)
                                   (3 :branch-nil 2 miss) (4 :return 0)
                                   (5 :label miss) (6 :return ,result))))
                (machine (build-assigned-machine core 938 1 :target :x64)))
           (x64-predicate-branches (machine-function-cfg machine)
                                   (schedule-assignment machine)))))
  (dolist (kind '(:function :null :cons :list :atom :character :string :symbol :single-float))
    (let ((pairs (tag-branches kind '(:symbol 1 0) 0)))
      (assert (eq (gethash 1 pairs) :omit))
      (assert (eq (gethash 2 pairs) :omit))
      (assert (eq (second (gethash 3 pairs)) kind)))
    (assert (null (tag-branches kind '(:symbol 1 0) 2)))
    (assert (null (tag-branches kind '(:nil 1) 0)))))

(flet ((structure-pairs (truth variants result)
         (let* ((core (test-core 1 3
                                 `((1 ,@truth) (2 :structure 2 (:test nil ,variants) 0 1)
                                   (3 :branch-nil 2 miss) (4 :return ,@(when result (list result)))
                                   (5 :label miss) (6 :return))))
                (machine (build-assigned-machine core 938 1 :target :x64)))
           (emit-assigned-x64 machine)
           (x64-predicate-branches (machine-function-cfg machine)
                                   (schedule-assignment machine)))))
  (let ((pairs (structure-pairs '(:symbol 1 0) '((21 nil)) nil)))
    (assert (eq :omit (gethash 1 pairs)))
    (assert (eq :omit (gethash 2 pairs)))
    (assert (equal '(:structure 21) (cdr (gethash 3 pairs)))))
  (assert (null (structure-pairs '(:nil 1) '((21 nil)) nil)))
  (assert (null (structure-pairs '(:symbol 1 0) '((21 nil) (22 nil)) nil)))
  (assert (null (structure-pairs '(:symbol 1 0) '((21 nil)) 2))))

(flet ((repeat-test (high)
         (let* ((core (test-core 1 3
                                 `((1 :symbol 1 0) (2 :fixnum-test 2 0 1 0 100)
                                   (3 :branch-nil 2 miss)
                                   (4 :symbol 1 0) (5 :fixnum-test 2 0 1 0 ,high)
                                   (6 :branch-nil 2 miss) (7 :return 0)
                                   (8 :label miss) (9 :return 0))))
                (machine (build-assigned-machine core 939 1 :target :x64)))
           (gethash 6 (x64-predicate-branches (machine-function-cfg machine) (schedule-assignment machine))))))
  (assert (eq :omit (repeat-test 100)))
  (assert (equal (cdr (repeat-test 99)) '(0 99 :tag))))

;; A normal entry established the type but cannot establish the tighter
;; bound. OSR can enter with neither fact, so it must test both.
(let* ((core (test-core 2 5 '((1 :symbol 2 0) (2 :fixnum-test 3 0 2 0 100)
                              (3 :branch-nil 3 miss) (4 :label head) (5 :poll)
                              (6 :symbol 2 0) (7 :fixnum-test 3 0 2 0 99)
                              (8 :branch-nil 3 miss) (9 :branch-nil 1 head)
                              (10 :return 0) (11 :label miss) (12 :return 1))))
       (normal (build-assigned-machine core 939 1 :target :x64))
       (osr (build-osr-machine core 939 1 :x64 (register-bank :x64))))
  (assert (eq :tag (machine-op-interval-proof (live-site normal 7))))
  (assert (null (machine-op-interval-proof (live-site osr 7))))
  (assert (zerop (machine-op-fixnum-mask (live-site osr 7)))))

(flet ((result-test (input high)
         (let* ((core (test-core 2 7
                        `((1 :array-size 2 0) (2 ,input 3 1) (3 :add 4 2 3)
                          (4 :symbol 5 0) (5 :fixnum-test 6 4 5 ,+fix-low+ ,high)
                          (6 :branch-nil 6 miss) (7 :return 4)
                          (8 :label miss) (9 :return 0))))
                (machine (build-assigned-machine core 939 1 :target :x64))
                (pairs (x64-predicate-branches (machine-function-cfg machine)
                                               (schedule-assignment machine))))
           (gethash 6 pairs))))
  ;; Only a full-width test of two proved inputs has an overflow-only
  ;; miss. A smaller bound can fail even if ADD did not overflow.
  (assert (eq :overflow (first (result-test :array-size +fix-high+))))
  (assert (not (eq :overflow (first (result-test :array-size 127)))))
  (assert (not (eq :overflow (first (result-test :copy +fix-high+))))))

(flet ((comparison (a b value result &optional (kind :constant))
         (let* ((core (test-core 1 2
                                 `((1 ,kind 1 ,value) (2 :branch-eq ,a ,b hit)
                                   (3 :return ,result) (4 :label hit) (5 :return 0))))
                (machine (build-assigned-machine core 940 1 :target :x64)))
           (x64-immediate-branches machine (schedule-assignment machine)))))
  (assert (eq :omit (gethash 1 (comparison 0 1 0 0))))
  (assert (zerop (car (gethash 2 (comparison 1 0 0 0)))))
  (assert (null (comparison 1 1 0 0)))
  (assert (null (comparison 0 1 0 1)))
  (assert (null (comparison 0 1 65 1 :character)))
  (assert (= (logior (ash 65 4) egcl.abi::+character-tag+)
             (car (gethash 2 (comparison 0 1 65 0 :character)))))
  (assert (= (logior (ash #x10ffff 4) egcl.abi::+character-tag+)
             (car (gethash 2 (comparison 1 0 #x10ffff 0 :character)))))
  ;; CMP sign-extends its immediate to 64 bits after tagging.
  (dolist (n '(-1073741824 -65 -64 1 63 64 1073741823))
    (assert (= (* 2 n) (car (gethash 2 (comparison 0 1 n 0))))))
  (dolist (n '(-1073741825 1073741824))
    (assert (null (comparison 0 1 n 0)))))

(let* ((ops '((1 :constant 1 0) (2 :label head) (3 :poll)
              (4 :exit-ge 1 0 done) (5 :constant 2 1) (6 :add 1 1 2)
              (7 :jump head) (8 :label done) (9 :return 1)))
       (core (test-core 1 3 ops)))
  (multiple-value-bind (cfg regions) (build-loop-ssa core 11 1)
    (declare (ignore cfg))
    (let ((schedule (make-move-schedule)) (layout (copy-list ops)))
      (setf (fourth layout) '(4 :exit-ge 1 0 stub))
      (let ((inverted (x64-rotate-exits layout schedule regions)))
        (assert (gethash 4 inverted))
        (assert (eq (gethash 4 inverted) (gethash 7 inverted)))
        (assert (equal (mapcar #'first layout) '(1 7 5 6 2 3 4 8 9)))
        (assert (equal (seventh layout) '(4 :exit-ge 1 0 stub))))
      (dolist (id '(2 7))
        (setf (gethash id (move-schedule-before schedule)) '(:move))
        (assert (null (x64-rotate-exits (copy-list ops) schedule regions)))
        (remhash id (move-schedule-before schedule)))
      (let ((redirected (copy-list ops)))
        (setf (seventh redirected) '(7 :jump stub))
        (assert (null (x64-rotate-exits redirected schedule regions)))))))

(loop for test in '((4 :branch-eq 1 0 done) (4 :branch-nil 1 done))
      for ops = `((1 :constant 1 0) (2 :label head) (3 :poll)
                  ,test (5 :jump step) (6 :label done)
                  (7 :return 1) (8 :label step) (9 :constant 2 1)
                  (10 :add 1 1 2) (11 :jump head))
      for core = (test-core 1 3 ops) do
  (multiple-value-bind (cfg regions) (build-loop-ssa core 11 1)
    (declare (ignore cfg))
    (let* ((schedule (make-move-schedule))
           (placed (x64-layout-failures (copy-list ops) schedule regions)))
      ;; Preserve a retargeted exit (its shuffle can recover the counter).
      (setf (fourth placed) (retarget-branch test 'stub))
      (let* ((layout (copy-list placed))
             (inverted (x64-rotate-exits layout schedule regions)))
        (assert (eq (gethash 4 inverted) 'step))
        (assert (equal (mapcar #'first layout) '(1 11 8 9 10 2 3 4 5 6 7)))
        (assert (equal (ninth layout) '(5 :jump stub))))
      ;; A split, or a latch redirected through its own edge stub,
      ;; must keep the original layout and branch sense.
      (dolist (id '(2 5 8 11))
        (setf (gethash id (move-schedule-before schedule)) '(:move))
        (assert (null (x64-rotate-exits (copy-list placed) schedule regions)))
        (remhash id (move-schedule-before schedule)))
      (setf (gethash 4 (move-schedule-after schedule)) '(:move))
      (assert (null (x64-rotate-exits (copy-list placed) schedule regions)))
      (remhash 4 (move-schedule-after schedule))
      (setf (nth 8 placed) '(11 :jump stub))
      (assert (null (x64-rotate-exits (copy-list placed) schedule regions))))))

;; The jump's edge reads the result of its input split. A forced Before
;; exit must see only the split, and a conditional edge still needs a stub.
(let* ((core (test-core 2 2 '((1 :branch-eq 0 1 done) (2 :jump done)
                              (3 :label done) (4 :return 0))))
       (m (build-assigned-machine core 11 1 :target :x64))
       (cfg (machine-function-cfg m))
       (plan (machine-function-assignment m))
       (at (gethash (live-site m 2) (live-plan-positions (machine-function-liveness m))))
       (split '(((:reg 3) (:reg 2))))
       (save '(((:slot 0) (:reg 3)))))
  (setf (gethash at (assignment-splits plan)) split
        (gethash (first (bb-outgoing (at-site cfg 2))) (assignment-edges plan)) save
        (gethash (find :eq (bb-outgoing (at-site cfg 1)) :key #'arc-kind)
                 (assignment-edges plan)) save)
  (let ((schedule (schedule-assignment m :inline-jumps t)))
    (assert (equal (gethash 2 (move-schedule-before schedule)) (append split save)))
    (assert (null (gethash 2 (move-schedule-targets schedule))))
    (assert (equal (move-schedule-stubs schedule)
                   (list (list (gethash 1 (move-schedule-targets schedule)) save 'done)))))
  (assert (equal split (gethash 2 (move-schedule-before (schedule-assignment m))))))

;; Keep the old trampoline for other predecessors and resume PCs. Only
;; the adjacent conditional can bypass it, and only if it has no moves.
(dolist (test '((1 :branch-eq 0 1 miss) (1 :branch-nil 0 miss) (1 :branch-real-ge 0 1 miss 1)))
  (let* ((consumer (when (eq :branch-real-ge (second test)) '((9 :bind-values 0))))
         (ops (list* test '(2 :jump body) '(3 :label miss) '(4 :jump exit)
                     (append consumer '((5 :label body) (6 :return 1) (7 :label exit) (8 :return 0)))))
         (schedule (make-move-schedule)))
    (setf (gethash 2 (move-schedule-before schedule)) '(:save))
    (let ((layout (x64-layout-failures (copy-list ops) schedule)))
      (assert (equal (first layout) (retarget-branch test 'exit)))
      (assert (equal (second layout) '(2 :inline-keep)))
      (assert (equal (mapcar #'first layout) (if consumer '(1 2 5 6 7 8 9 3 4) '(1 2 5 6 7 8 3 4))))
      ;; The outlined jump is the writer's final transfer.
      (egcl.abi::emit-baseline 11 1 2 2 layout nil nil nil nil nil (constantly nil)))
    (assert (equal ops (x64-layout-failures (copy-list ops) schedule nil t)))
    (dolist (table (list (move-schedule-before schedule) (move-schedule-after schedule)))
      (dolist (id '(3 4))
        (setf (gethash id table) '(:move))
        (assert (equal ops (x64-layout-failures (copy-list ops) schedule)))
        (remhash id table)))
    (setf (first ops) (retarget-branch test 'stub))
    (assert (equal ops (x64-layout-failures (copy-list ops) schedule)))))

(dolist (packet '(nil ((5 :bind-values 2))))
  (let* ((ops `((1 :branch-eq 0 1 exit) (2 :jump step) (3 :label exit)
                (4 :return 0) ,@packet (6 :label step) (7 :return 1)))
         (block (make-basic-block :instructions (list (make-instruction :id 1))))
         (region (make-natural-loop :exits (list (arc block (make-basic-block) :eq))))
         (schedule (make-move-schedule))
         (layout (x64-layout-failures (copy-list ops) schedule (list region))))
    (assert (equal (mapcar #'first layout)
                   (if packet '(1 2 6 7 5 3 4) '(1 2 6 7 3 4))))
    (assert (equal (second layout) '(2 :inline-keep)))
    (assert (equal ops (x64-layout-failures (copy-list ops) schedule)))
    (setf (gethash 6 (move-schedule-before schedule)) '(:shuffle))
    (assert (equal ops (x64-layout-failures (copy-list ops) schedule (list region))))))

(let* ((ops '((1 :jump ok) (2 :label miss) (3 :symbol 2 0)
              (4 :call 3 0 0 2) (5 :numeric-failure) (6 :label ok) (7 :return 0)))
       (layout (x64-layout-failures (copy-list ops) (make-move-schedule))))
  (assert (equal (mapcar #'first layout) '(1 6 7 2 3 4 5))))

(let* ((ops '((1 :jump ok) (2 :label miss) (3 :literal 2 0)
              (4 :call 3 0 0 2) (5 :numeric-failure) (6 :label ok) (7 :return 0)))
       (schedule (make-move-schedule))
       (layout (x64-layout-failures (copy-list ops) schedule)))
  (assert (equal (mapcar #'first layout) '(1 6 7 2 3 4 5)))
  (assert (equal (first layout) '(1 :inline-keep)))
  (assert (equal (first ops) '(1 :jump ok)))
  (setf (gethash 6 (move-schedule-before schedule)) '(:move))
  (assert (equal ops (x64-layout-failures (copy-list ops) schedule)))
  (remhash 6 (move-schedule-before schedule))
  (setf (gethash 1 (move-schedule-after schedule)) '(:move))
  (assert (equal ops (x64-layout-failures (copy-list ops) schedule))))

(defun allocation-must-fail (machine plan)
  (assert (handler-case (progn (verify-assignment machine plan) nil) (error () t))))

(defun allocated-inputs (machine plan site)
  (let* ((op (live-site machine site))
         (point (gethash op (live-plan-positions (machine-function-liveness machine)))))
    (loop for name in (machine-op-inputs op) collect (assigned-location plan name point))))

(let ((egcl.abi::*machine-target* :x64))
  (flet ((guarded-test (op high profile)
           (build-helper-machine
            (test-core 2 5 `((1 ,op 2 0 1) (2 :symbol 3 0)
                             (3 :fixnum-test 4 2 3 ,+fix-low+ ,high)
                             (4 :branch-nil 4 miss) (5 :return 2)
                             (6 :label miss) (7 :return 0)))
            profile)))
    (dolist (op '(:add :sub))
      (let* ((m (guarded-test op +fix-high+ #(1 400 400 0 0 0)))
             (pairs (x64-predicate-branches (machine-function-cfg m) (schedule-assignment m)))
             (narrow (guarded-test op 127 #(1 400 400 0 0 0)))
             (generic (guarded-test op +fix-high+ #(1 0 400 0 0 0))))
        (assert (eq :omit (gethash 4 pairs)))
        (assert (eq :tag (assigned-leaf-interval-proof
                          (gethash 3 (move-schedule-leaves (schedule-assignment narrow))))))
        (assert (zerop (machine-op-fixnum-mask (live-site generic 3))))
        (setf (machine-op-fixnum-mask (live-site generic 3)) 1)
        (allocation-must-fail generic (machine-function-assignment generic))))))

;; A sampled byte read supports range reasoning only behind an exiting
;; layout and bounds guard. At exactly 95% the add is safe even if the
;; profile lies. On a mismatch T1 performs the read and the addition.
(let* ((core (test-core 2 5 '((1 :aref 2 0 1) (2 :constant 3 1)
                              (3 :add 4 2 3) (4 :return 4))))
       (egcl.abi::*machine-target* :x64)
       (hot (build-helper-machine core #(1 380 400 0 0 0))))
  (assert (eq :guard-aref (machine-op-opcode (live-site hot 1))))
  (assert (eq :add (machine-op-opcode (live-site hot 3))))
  (assert (zerop (machine-op-fixnum-mask (live-site hot 1))))
  (dolist (samples '(#(1 379 400 0 0 0) #(1 255 255 0 0 0) #(1 0 400 0 0 0) #(9 400 400 0 0 0)))
    (let ((m (build-helper-machine core samples)))
      (assert (not (eq :guard-aref (machine-op-opcode (live-site m 1)))))
      (assert (not (eq :add (machine-op-opcode (live-site m 3)))))))
  (setf (machine-op-fixnum-mask (live-site hot 1)) 2)
  (allocation-must-fail hot (machine-function-assignment hot)))

(let* ((egcl.abi::*machine-target* :x64)
       (core (test-core 2 3 '((1 :aref 2 0 1) (2 :return 2))))
       (op (live-site (build-helper-machine core #(1 0 400 0 0 380)) 1)))
  (assert (eq :guard-aref (machine-op-opcode op)))
  (assert (eql egcl.abi::+string-layout+ (machine-op-immediate op)))
  (assert (eq :string (x64-array-assumption op)))
  (dolist (samples '(#(1 0 400 0 0 379) #(1 0 255 0 0 255)))
    (assert (not (eq :guard-aref
                     (machine-op-opcode (live-site (build-helper-machine core samples) 1)))))))

;; A packed read proves an unsigned 16-bit value only after checking
;; the layout. At the exact threshold, it can feed a second packed
;; array without narrowing. The verifier must reject either lost proof.
(let* ((egcl.abi::*machine-target* :x64)
       (core (test-core 3 8 '((1 :constant 3 0) (2 :constant 4 1)
                              (3 :label head) (4 :poll) (5 :exit-ge 3 2 done)
                              (6 :constant 5 31) (7 :logand 6 3 5)
                              (8 :aref 7 0 6) (9 :store 7 1 6 7)
                              (10 :add 3 3 4) (11 :jump head)
                              (12 :label done) (13 :return 3))))
       (m (build-helper-machine core #(8 0 400 0 380 0 9 0 400 0 380 0)))
       (store (live-site m 9))
       (check (assoc 1 (machine-function-entry-checks m))))
  (assert (eq :u16-read (machine-op-opcode (live-site m 8))))
  (assert (eq :u16-write (machine-op-opcode store)))
  (assert (equal check '(1 :u16s 32 9)))
  (setf (second check) :octets)
  (allocation-must-fail m (machine-function-assignment m))
  (setf (second check) :u16s (third check) 31)
  (allocation-must-fail m (machine-function-assignment m))
  (setf (third check) 32 (machine-op-interval-proof store) nil)
  (allocation-must-fail m (machine-function-assignment m))
  (let ((cold (build-helper-machine core #(8 0 400 0 379 0 9 0 400 0 400 0))))
    (assert (eq :guard-u16-store (machine-op-opcode (live-site cold 9))))))

;; A sampled simple-vector read must keep both its entry layout guard
;; and enough room for every possible successful masked subscript.
(let ((egcl.abi::*machine-target* :x64))
  (flet ((masked (mask samples)
           (build-helper-machine
            (test-core 2 5 `((1 :constant 2 ,mask) (2 :logand 3 1 2)
                             (3 :aref 4 0 3) (4 :return 4)))
            samples)))
    (let* ((machine (masked 31 #(3 0 400 380 0 0)))
           (check (first (machine-function-entry-checks machine))))
      (assert (equal check '(0 :vector 32 3)))
      (assert (eq :vector-read (machine-op-opcode (live-site machine 3))))
      (setf (third check) 31)
      (allocation-must-fail machine (machine-function-assignment machine))
      (setf (third check) 32 (second check) :octets)
      (allocation-must-fail machine (machine-function-assignment machine))
      (setf (machine-function-entry-checks machine) nil)
      (allocation-must-fail machine (machine-function-assignment machine)))
    (dolist (mask '(-1 #x3fffffff))
      (assert (not (machine-function-entry-checks (masked mask #(3 0 400 400 0 0))))))
    (dolist (samples '(#(3 0 400 379 0 0) #(3 0 255 255 0 0) #(3 0 400 0 0 0)))
      (assert (not (machine-function-entry-checks (masked 31 samples)))))))

(let ((egcl.abi::*machine-target* :x64))
  (flet ((walk (bound &optional (owner 0) (seed 0) (step 1) (test '(:exit-ge 3 2))
                       (samples #(6 400 400 0 0 0)))
           (build-helper-machine
            (test-core 2 6
                       `(,bound (2 :constant 3 ,seed)
                         (3 :label head) (4 :poll) (5 ,@test done)
                         (6 :aref 4 ,owner 3) (7 :constant 5 ,step)
                         (8 :add 3 3 5) (9 :jump head) (10 :label done) (11 :return 3)))
            samples)))
    (let* ((bound '(1 :vector-call 2 :length 0))
           (samples #(6 0 400 400 0 0))
           (simple (walk bound 0 1 2 '(:exit-ge 3 2) samples)))
      (assert (equal '((0 :vector 0 6)) (machine-function-entry-checks simple)))
      (assert (eq :vector-read (machine-op-opcode (live-site simple 6))))
      (assert (eq :induction (machine-op-no-overflow (live-site simple 8))))
      (dolist (unsafe (list (walk bound 1 0 1 '(:exit-ge 3 2) samples)
                            (walk bound 0 0 2 '(:branch-eq 3 2) samples)
                            (walk bound 0 -1 1 '(:exit-ge 3 2) samples)))
        (assert (null (machine-function-entry-checks unsafe)))
        (assert (null (instruction-layout-hint (machine-op-source (live-site unsafe 6)))))))
    (let* ((fixed (walk '(1 :constant 2 100)))
           (check (first (machine-function-entry-checks fixed))))
      (assert (eq :octet-read (machine-op-opcode (live-site fixed 6))))
      (assert (equal check '(0 :octets 100 6)))
      (setf (third check) 99)
      (allocation-must-fail fixed (machine-function-assignment fixed))
      (setf (third check) 100 (fourth check) 8)
      (allocation-must-fail fixed (machine-function-assignment fixed))
      (setf (fourth check) 6 (machine-function-osr-headers fixed)
            (list (natural-loop-header (first (machine-function-regions fixed)))))
      (allocation-must-fail fixed (machine-function-assignment fixed)))
    (assert (equal '((0 :octets 0 6))
                   (machine-function-entry-checks (walk '(1 :vector-call 2 :length 0)))))
    (dolist (test '((:branch-eq 3 2) (:branch-eq 2 3)))
      (let* ((size '(1 :vector-call 2 :length 0))
             (m (walk size 0 0 1 test)))
        (assert (equal '((0 :octets 0 6)) (machine-function-entry-checks m)))
        (assert (equal '((0 :octets 100 6))
                       (machine-function-entry-checks (walk '(1 :constant 2 100) 0 0 1 test))))
        (setf (machine-function-osr-headers m)
              (list (natural-loop-header (first (machine-function-regions m)))))
        (allocation-must-fail m (machine-function-assignment m))
        (dolist (unsafe (list (walk size 1 0 1 test)
                              (walk size 0 -1 1 test)
                              (walk size 0 0 -1 test)
                              (walk size 0 0 2 test)
                              (walk '(1 :constant 2 -1) 0 0 1 test)
                              (walk '(1 :copy 2 1) 0 0 1 test)))
          (assert (null (machine-function-entry-checks unsafe)))
          (assert (eq :guard-aref (machine-op-opcode (live-site unsafe 6)))))))
    (dolist (test '((:exit-ge 3 2) (:branch-real-ge 3 2)))
      (let* ((m (walk '(1 :vector-call 2 :length 0) 0 1 2 test))
             (compare (live-site m 5)) (step (live-site m 8)))
        (assert (= 3 (machine-op-fixnum-mask compare)))
        (assert (equal '(:flags) (machine-op-clobbers compare)))
        (assert (eq :add (machine-op-opcode step)))
        (assert (eq :induction (machine-op-no-overflow step)))
        (assert (eql 4 (machine-op-immediate step)))
        (setf (machine-op-immediate step) 6)
        (allocation-must-fail m (machine-function-assignment m)))
      (assert (equal '((0 :octets 100 6))
                     (machine-function-entry-checks (walk '(1 :constant 2 100) 0 1 2 test))))
      (assert (equal '((0 :octets 0 6))
                     (machine-function-entry-checks (walk '(1 :vector-call 2 :length 0) 0 2 3 test)))))
    (dolist (m (list (walk '(1 :vector-call 2 :length 0) 1)
                     (walk '(1 :constant 2 100) 0 -1)
                     (walk '(1 :constant 2 100) 0 1 -2)
                     (walk '(1 :constant 2 100) 0 1 +fix-high+)
                     (walk '(1 :constant 2 100) 0 1 1 '(:branch-eq 3 2))
                     (walk '(1 :constant 2 0))
                     (walk '(1 :constant 2 #x40000000))))
      (assert (null (machine-function-entry-checks m)))
      (assert (eq :guard-aref (machine-op-opcode (live-site m 6)))))))

;; A ring buffer index is bounded by both the seed and the mask.
;; The backedge alone says nothing about a caller-supplied start.
(let ((egcl.abi::*machine-target* :x64))
  (flet ((ring (seed)
           (build-helper-machine
            (test-core 2 6
                       `(,seed (2 :label head) (3 :poll)
                         (4 :aref 3 0 2) (5 :branch-eq 3 1 done)
                         (6 :constant 4 1) (7 :add 2 2 4)
                         (8 :constant 5 31) (9 :logand 2 2 5) (10 :jump head)
                         (11 :label done) (12 :return 2)))
            #(4 400 400 0 0 0))))
    (let* ((m (ring '(1 :constant 2 0))) (check (first (machine-function-entry-checks m))))
      (assert (equal check '(0 :octets 32 4)))
      (assert (eq :octet-read (machine-op-opcode (live-site m 4))))
      (setf (third check) 31)
      (allocation-must-fail m (machine-function-assignment m)))
    (dolist (seed '((1 :copy 2 1) (1 :constant 2 -1)))
      (let ((m (ring seed)))
        (assert (null (machine-function-entry-checks m)))
        (assert (eq :guard-aref (machine-op-opcode (live-site m 4))))))))

;; The next index may be computed eagerly, even on a zero-trip path.
;; Dominating the backedge does not mean the test dominates this ADD.
(let* ((egcl.abi::*machine-target* :x64)
       (core (test-core 1 7
               '((1 :vector-call 1 :length 0) (2 :constant 2 1)
                 (3 :label head) (4 :poll) (5 :constant 3 2)
                 (6 :add 4 2 3) (7 :branch-real-ge 2 1 done)
                 (8 :aref 5 0 2) (9 :copy 2 4) (10 :jump head)
                 (11 :label done) (12 :return 4))))
       (m (build-helper-machine core #(8 400 400 0 0 0)))
       (step (live-site m 6)))
  (assert (eq :octet-read (machine-op-opcode (live-site m 8))))
  (assert (not (eq :induction (machine-op-no-overflow step))))
  (setf (machine-op-no-overflow step) :induction)
  (allocation-must-fail m (machine-function-assignment m)))

;; The comparison must dominate the read and every path to the latch.
;; A general real comparison can rotate only after selection has
;; proved both operands. Keep the copy, poll and exit stub in order.
(let* ((ops '((1 :vector-call 1 :length 0) (2 :constant 2 1)
              (3 :label head) (4 :poll) (5 :copy 3 2)
              (6 :branch-real-ge 3 1 done 1)
              (7 :svref 4 0 2 2) (8 :constant 5 2)
              (9 :add 2 2 5) (10 :jump head) (11 :bind-values 6)
              (12 :label done) (13 :return 2)))
       (m (build-assigned-machine (test-core 1 7 ops) 1 1 :target :x64 :guard-fixnums :helper))
       (regions (machine-function-regions m))
       (schedule (schedule-assignment m))
       (test (gethash 6 (move-schedule-comparisons schedule)))
       (layout (copy-list ops)))
  (setf (sixth layout) '(6 :branch-real-ge 3 1 stub 1))
  (let ((inverted (x64-rotate-exits layout schedule regions)))
    (assert (gethash 6 inverted))
    (assert (eq (gethash 6 inverted) (gethash 10 inverted)))
    (assert (equal (mapcar #'first layout) '(1 2 10 7 8 9 3 4 5 6 11 12 13)))
    (assert (eq (fifth (tenth layout)) 'stub)))
  (setf (assigned-comparison-fixnum-mask test) 1)
  (assert (null (x64-rotate-exits (copy-list ops) schedule regions)))
  (remhash 6 (move-schedule-comparisons schedule))
  (assert (null (x64-rotate-exits (copy-list ops) schedule regions))))

;; The branch snapshot still needs two T1 homes after the comparison
;; bypasses its temporary. Reject an unrelated physical source for it.
(let* ((core (test-core 1 7
                        '((1 :vector-call 1 :length 0) (2 :constant 2 1)
                          (3 :label head) (4 :poll) (5 :copy 3 2)
                          (6 :branch-real-ge 3 1 done 1)
                          (7 :svref 4 0 2 2) (8 :constant 5 2)
                          (9 :add 2 2 5) (10 :jump head) (11 :label done) (12 :return 2))))
       (m (build-assigned-machine core 1 1 :target :x64 :guard-fixnums :helper))
       (plan (machine-function-assignment m))
       (snapshot (instruction-before (machine-op-source (live-site m 6))))
       (recipe (gethash (resume-state-key snapshot) (assignment-recipes plan)))
       (sources (frame-recipe-sources recipe)))
  (assert (eq :dead (machine-op-opcode (live-site m 5))))
  (assert (and (assoc 2 sources) (assoc 3 sources)
               (equal (second (assoc 2 sources)) (second (assoc 3 sources)))))
  (setf (second (assoc 3 sources)) (second (assoc 1 sources)))
  (allocation-must-fail m plan))

;; A generic LENGTH is private to the loop test. A new core must
;; carry the protecting entry guard. Reject external entries, live
;; scratch values and mutations even when the stride is unchanged.
(let ((egcl.abi::*machine-target* :x64))
  (flet ((walk (hoisted &key (read :svref) before extra samples)
           (let* ((ops `((1 :constant 2 1) ,@before
                         (2 :label outer) (3 :poll) (4 :copy 3 2)
                         (5 :copy 4 0) (6 :constant 5 0) (7 :symbol 6 0)
                         (8 :tag-test 7 4 6 :list) (9 :branch-nil 7 vector)
                         (10 :label walk) (11 :branch-nil 4 join) (12 :poll)
                         (13 :cdr 4 4 0) (14 :constant 8 1) (15 :add 5 5 8)
                         (16 :jump walk) (17 :label vector) (18 :vector-call 5 :length 4)
                         (19 :label join) (20 :branch-real-ge 3 5 done 1)
                         (21 ,read 9 0 2) ,@extra (22 :constant 10 2)
                         (23 :add 2 2 10) (24 :jump outer) (25 :label done) (26 :return 2)))
                  (core (test-core 2 11 ops))
                  (machine (build-helper-machine core samples))
                  (result (cfg-core (machine-function-cfg machine))))
             (assert (eq (core-function-operations core) ops))
             (if hoisted
                 (progn
                   (assert (assoc 0 (machine-function-entry-checks machine)))
                   (let ((ids (mapcar #'first (core-function-operations result))))
                     (assert (< (position 18 ids) (position 2 ids) (position 20 ids)))))
                 (assert (eq result core))))))
    (walk t)
    (walk t :read :aref :samples #(21 400 400 0 0 0))
    (walk nil :read :aref)
    (walk nil :extra '((27 :copy 0 1)))
    (walk nil :extra '((27 :copy 5 1)))
    (walk nil :extra '((27 :copy 10 4)))
    (walk nil :before '((27 :branch-nil 1 outer)))))

;; Rebinding the limit destroys invariance even with a unit stride.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (variant '(:bypass :rebind :skip-test))
    (let* ((core (test-core 2 6
                   `((1 :vector-call 2 :length 0) (2 :constant 3 0)
                     (3 :label head) (4 :poll)
                     ,@(case variant
                         (:bypass '((5 :branch-nil 1 read)))
                         (:skip-test '((5 :branch-nil 1 advance))))
                     (6 :branch-eq 2 3 done) (7 :label read) (8 :aref 4 0 3)
                     (9 :label advance) (10 :constant 5 1) (11 :add 3 3 5)
                     ,@(when (eq variant :rebind) '((12 :copy 2 1)))
                     (13 :jump head) (14 :label done) (15 :return 3))))
           (m (build-helper-machine core #(8 400 400 0 0 0))))
      (assert (eq :guard-aref (machine-op-opcode (live-site m 8))))
      (assert (null (machine-function-entry-checks m))))))

(flet ((probe (index &optional osr)
         (let ((core (test-core 2 6
                       `((1 :constant 2 100) (2 :constant 3 0)
                         (3 :label head) (4 :poll) (5 :exit-ge 3 2 done)
                         (6 :vector-call 4 :try-octet 0 ,index)
                         (7 :constant 5 1) (8 :add 3 3 5)
                         (9 :jump head) (10 :label done) (11 :return 3)))))
           (if osr (build-osr-machine core 929 1 :x64 (register-bank :x64))
               (build-assigned-machine core 929 1 :target :x64)))))
  (let ((op (live-site (probe 3) 6)))
    (assert (= 2 (machine-op-fixnum-mask op)))
    (assert (not (machine-op-in-bounds op))))
  (dolist (m (list (probe 1) (probe 1 t)))
    (let ((op (live-site m 6)))
      (assert (zerop (machine-op-fixnum-mask op)))
      (setf (machine-op-fixnum-mask op) 2)
      (allocation-must-fail m (machine-function-assignment m)))))

(flet ((walk (owner seed step &optional osr)
         (let ((core (test-core 2 7
                       `((1 :vector-call 2 :length 0) (2 :constant 3 ,seed)
                         (3 :label head) (4 :poll) (5 :exit-ge 3 2 done)
                         (6 :svref 4 ,owner 3) (7 :constant 5 ,step)
                         (8 :add 3 3 5) (9 :jump head) (10 :label done) (11 :return 3)))))
           (if osr (build-osr-machine core 929 1 :x64 (register-bank :x64))
               (build-assigned-machine core 929 1 :target :x64)))))
  (dolist (m (list (walk 0 0 1) (walk 0 0 2) (walk 0 1 2) (walk 0 3 7)))
    (assert (machine-op-in-bounds (live-site m 6))))
  (dolist (m (list (walk 1 0 1) (walk 0 -1 1) (walk 0 0 -2) (walk 0 1 +fix-high+)
                   (walk 0 1 2 t) (walk 0 0 1 t)))
    (let ((op (live-site m 6)))
      (assert (not (machine-op-in-bounds op)))
      (setf (machine-op-in-bounds op) t)
      (allocation-must-fail m (machine-function-assignment m)))))

(dolist (tag '((0 :list t) (1 :list nil) (0 :atom nil)))
  ;; A fabricated length can only be ignored on a path excluded by
  ;; the retained owner guard. A test of another object proves nothing.
  (destructuring-bind (tested kind expected) tag
    (let* ((core (test-core 2 8
                   `((1 :constant 6 0) (2 :tag-test 7 ,tested 6 ,kind)
                     (3 :branch-nil 7 vector) (4 :constant 2 999) (5 :jump join)
                     (6 :label vector) (7 :vector-call 2 :length 0)
                     (8 :label join) (9 :constant 3 0) (10 :label head)
                     (11 :poll) (12 :exit-ge 3 2 done) (13 :svref 4 0 3)
                     (14 :constant 5 1) (15 :add 3 3 5) (16 :jump head)
                     (17 :label done) (18 :return 3))))
           (machine (build-assigned-machine core 930 1 :target :x64))
           (op (live-site machine 13)))
      (assert (eq expected (not (null (machine-op-in-bounds op)))))
      (unless expected
        (setf (machine-op-in-bounds op) t)
        (allocation-must-fail machine (machine-function-assignment machine))))))

(flet ((last-check (ops)
         (let* ((machine (build-assigned-machine (test-core 2 6 ops) 929 1 :target :x64))
                (proofs (x64-access-proofs machine (schedule-assignment machine))))
           (and proofs (gethash 4 proofs)))))
  (assert (eq :list (last-check '((1 :car 2 0) (2 :copy 3 0) (3 :label next)
                                  (4 :cdr 4 3) (5 :return 2 4)))))
  (assert (eq :list (last-check '((1 :require-cons 0) (4 :car 4 0) (5 :return 4)))))
  (assert (eq :list (last-check '((1 :cdr 2 0) (4 :require-cons 0) (5 :return 2)))))
  (assert (not (last-check '((1 :car 2 0) (2 :copy 0 1) (4 :cdr 4 0) (5 :return 2 4)))))
  (assert (not (last-check '((1 :branch-nil 1 join) (2 :car 2 0) (3 :label join)
                             (4 :cdr 4 0) (5 :return 4))))))

(flet ((reader-proof (prefix owner layout &optional fallback)
         (let* ((ops (append prefix
                             `((5 :structure 4 (:read 1 ((,layout nil))) ,owner)
                               (6 :return 4)) fallback))
                (machine (build-assigned-machine (test-core 2 5 ops) 929 1 :target :x64))
                (proofs (x64-access-proofs machine (schedule-assignment machine))))
           (emit-assigned-x64 machine)
           (and proofs (gethash 5 proofs)))))
  (flet ((joined (other)
           (reader-proof `((10 :structure 2 (:test nil ((7 nil))) 0 1)
                           (11 :branch-nil 2 indirect) (12 :jump success)
                           (13 :label indirect) (14 :copy 0 1)
                           (15 :structure 2 (:test nil ((,other nil))) 0 1)
                           (16 :branch-nil 2 fail) (17 :jump success)
                           (18 :label fail) (19 :return 1) (20 :label success)) 0 7)))
    (assert (eq :record (joined 7)))
    (assert (not (joined 8))))
  ;; Only the non-NIL edge of a single-layout predicate proves
  ;; the receiver's layout. Reads must still load the current field.
  (let ((prefix '((1 :structure 2 (:test nil ((7 nil))) 0 1)
                  (2 :branch-nil 2 miss) (3 :copy 3 0) (4 :poll))))
    (flet ((check (forms owner layout)
             (reader-proof forms owner layout '((7 :label miss) (8 :return 1)))))
      (assert (eq :record (check prefix 3 7)))
      (assert (not (check prefix 3 8)))
      (assert (not (check prefix 1 7)))
      (assert (not (check '((1 :structure 2 (:test nil ((7 nil) (8 nil))) 0 1)
                            (2 :branch-nil 2 miss)) 0 7)))))
  (assert (not (reader-proof '((1 :structure 2 (:test nil ((7 nil))) 0 1)
                               (2 :branch-nil 2 miss) (3 :return 1) (4 :label miss)) 0 7)))
  (assert (not (reader-proof '((1 :structure 2 (:test nil ((7 nil))) 0 1)
                               (2 :branch-nil 2 join) (3 :poll) (4 :label join)) 0 7)))
  ;; The first read proves only the layout of its own SSA receiver.
  (let ((prefix '((1 :structure 2 (:read 0 ((7 nil))) 0)
                  (2 :copy 3 0) (3 :poll) (4 :label next))))
    (assert (eq :record (reader-proof prefix 3 7)))
    (assert (not (reader-proof prefix 1 7)))
    (assert (not (reader-proof prefix 3 8))))
  (assert (not (reader-proof '((1 :branch-nil 1 join)
                               (2 :structure 2 (:read 0 ((7 nil))) 0)
                               (3 :label join)) 0 7)))
  (assert (not (reader-proof '((1 :structure 2 (:read 0 ((7 nil))) 0)
                               (2 :copy 0 1)) 0 7))))

;; The cache lookup can return NIL. Only its own non-NIL edge
;; establishes a four-element vector, including through a copy.
(flet ((line-read (index &optional (test 4) miss)
         (let* ((ops `((1 :structure 3 (:primary-line nil ((82 nil))) 0 1 2)
                       (2 :copy 4 3) (3 :branch-nil ,test other)
                       ,@(when miss '((4 :return 0) (5 :label other)))
                       (6 :constant 5 ,index) (7 :svref 6 3 5) (8 :return 6)
                       ,@(unless miss '((9 :label other) (10 :return 0)))))
                (machine (build-assigned-machine (test-core 3 7 ops) 929 1 :target :x64))
                (proofs (x64-access-proofs machine (schedule-assignment machine))))
           (and proofs (gethash 7 proofs)))))
  (assert (eql 3 (line-read 3)))
  (assert (eq :layout (line-read 4)))
  (assert (not (line-read 1 0)))
  (assert (not (line-read 1 4 t))))

;; Both arms must establish the layout of the exact vector selected at
;; the join. The shorter arm determines which indices need no check.
(flet ((joined (index right &optional (selected 1) (distance 0))
         (let* ((ops `((1 :branch-nil 2 other)
                       (2 :constant 3 2) (3 :svref 4 0 3) (4 :copy 5 0) (5 :jump join)
                       (6 :label other) ,@(unless (eq right :dynamic) '((7 :constant 3 1)))
                       ,(if right '(8 :svref 4 1 3) '(8 :copy 4 3))
                       ,@(loop for i below distance collect (list (+ 20 i) :label (gensym)))
                       (9 :copy 5 ,selected) (10 :label join)
                       (11 :constant 3 ,index) (12 :svref 6 5 3) (13 :return 6 4)))
                (machine (build-assigned-machine (test-core 4 7 ops) 928 1 :target :x64))
                (proofs (x64-access-proofs machine (schedule-assignment machine))))
           (and proofs (gethash 12 proofs)))))
  (assert (eql 1 (joined 1 t)))
  (assert (eq :layout (joined 2 t)))
  (assert (eq :layout (joined -1 t)))
  (assert (eq :layout (joined 0 :dynamic)))
  (assert (not (joined 0 t 1 20)))
  (assert (not (joined 0 nil)))
  (assert (not (joined 0 t 0))))

(dolist (index '(14 15 268435454 268435455))
  ;; A dominated index can be in bounds yet too large for signed disp32.
  (let* ((ops `((1 :constant 1 ,index) (2 :svref 2 0 1)
                (3 :constant 3 ,index) (4 :svref 4 0 3) (5 :return 2 4)))
         (machine (build-assigned-machine (test-core 1 5 ops) 928 1 :target :x64))
         (proofs (x64-access-proofs machine (schedule-assignment machine))))
    (assert (eql (gethash 4 proofs) (if (< index 268435455) index :bounds)))))

;; A value live through the store has already been saved by the call.
;; With only the barrier scratch registers available, use that home
;; instead of copying it into a new spill slot and back.
(let* ((*prefer-ties* t)
       (ops '((1 :call 4 0 3) (2 :svstore 5 0 1 4 8)
              (3 :add 6 2 4) (4 :return 6)))
       (m (build-assigned-machine (test-core 4 7 ops) 928 1 :target :x64 :bank '(2 6)))
       (plan (machine-function-assignment m))
       (block (at-site (machine-function-cfg m) 2))
       (edge (first (bb-incoming block))))
  (assert (not (find '(:slot 2) (gethash edge (assignment-edges plan))
                     :key #'second :test #'equal)))
  (emit-assigned-x64 m))

;; The dynamic simple-vector store uses RDX for the value and RSI
;; for the barriers. Other live registers survive the checked write.
(dolist (bank (list nil '(2 6) (register-bank :x64)))
  (let* ((ops '((1 :svstore 4 0 1 2 8) (2 :add 5 3 4) (3 :return 5)))
         (m (build-assigned-machine (test-core 4 6 ops) 928 1 :target :x64 :bank bank))
         (plan (machine-function-assignment m))
         (op (live-site m 1)))
    (assert (eq :leaf (machine-op-opcode op)))
    (assert (equal '(:fixed 2 6) (member :fixed (machine-op-clobbers op))))
    (dolist (loc (allocated-inputs m plan 1))
      (assert (not (member loc '((:reg 2) (:reg 6)) :test #'equal)))
      (when (> (length bank) 2) (assert (eq :reg (first loc)))))
    (when (> (length bank) 2)
      (assert (eq :reg (first (first (allocated-inputs m plan 2)))))
      (dolist (edge (bb-outgoing (at-site (machine-function-cfg m) 1)))
        (assert (null (gethash edge (assignment-edges plan))))))
    (emit-assigned-x64 m)))

(dolist (kind '(:store :svstore :char-store :schar-store))
  (dolist (returns '((0) (3) (0 3)))
    (let* ((ops `((1 ,kind 3 0 1 2) (2 :return ,@returns)))
           (m (build-assigned-machine (test-core 3 4 ops) 928 1 :target :x64))
           (op (live-site m 1)))
      ;; x64 SVSTORE is a register leaf. The other writers stay templates.
      (assert (eq (if (eq kind :svstore) :leaf :template) (machine-op-opcode op)))
      (assert (= 3 (length (machine-op-inputs op))))
      (assert (= (if (member 3 returns) 1 0) (length (machine-op-outputs op))))
      (emit-assigned-x64 m))))

(flet ((store-proof (ops)
         (let* ((machine (build-assigned-machine (test-core 2 7 ops) 928 1 :target :x64))
                (proofs (x64-access-proofs machine (schedule-assignment machine))))
           (and proofs (gethash 6 proofs)))))
  ;; A dominating read proves the layout of the same SSA vector, and
  ;; the bounds of lower slots only. A proven literal index is direct.
  (dolist (case '((0 0 0) (0 2 2) (0 3 :layout) (0 -1 :layout) (1 1 nil)))
    (destructuring-bind (owner index expected) case
      (let ((proof (store-proof
                    `((1 :constant 2 2) (2 :svref 3 0 2) (3 :copy 4 ,owner)
                      (4 :constant 5 ,index) (6 :svstore 6 4 5 3) (7 :return 6)))))
        (assert (eql proof expected)))))
  ;; The taken edge never checked the vector.
  (assert (not (store-proof '((1 :constant 2 1) (2 :branch-nil 1 join)
                              (3 :svref 3 0 2) (4 :label join)
                              (6 :svstore 6 0 2 1) (7 :return 6))))))

(dolist (live '(nil t))
  ;; The SVSTORE leaf reads its operands where they are. It takes the
  ;; index proof but never a store plan that omits the copies it reads.
  (let* ((ops `((1 :constant 2 1) (2 :svref 3 0 2)
                (3 :copy 4 1) (4 :copy 5 0) (5 :copy 6 2)
                (6 :svstore 7 5 6 4) (7 :return 7 ,(if live 4 3))))
         (machine (build-assigned-machine (test-core 2 8 ops) 928 1 :target :x64))
         (proofs (x64-access-proofs machine (schedule-assignment machine))))
    (assert (eql 1 (gethash 6 proofs)))
    (dolist (id '(3 4 5))
      (assert (null (gethash id proofs))))
    (emit-assigned-x64 machine)))

;; A preceding read proves slot one is in bounds. Only the private
;; result store is dead, even on the fast constant-displacement path.
(let* ((ops '((1 :constant 2 1) (2 :svref 3 0 2)
              (3 :svstore 4 0 2 1) (4 :return 3)))
       (m (build-assigned-machine (test-core 2 5 ops) 928 1 :target :x64))
       (proofs (x64-access-proofs m (schedule-assignment m))))
  (assert (eql 1 (gethash 3 proofs)))
  (assert (null (machine-op-outputs (live-site m 3))))
  (emit-assigned-x64 m))

;; A non-NIL predicate proves its original input, not the truth
;; operand or another definition of the same slot. The miss proves
;; nothing. Even fabricated incoming facts must fail verification.
(dolist (replace '(nil t))
  (let* ((core (test-core 2 4
                 `((1 :fixnum-test 2 0 1 -20 20)
                   ,@(when replace '((2 :copy 0 1)))
                   (3 :branch-nil 2 miss)
                   (4 :add 3 0 1) (5 :return 3)
                   (6 :label miss) (7 :add 3 0 1) (8 :return 3))))
         (m (build-assigned-machine core 939 1 :target :x64 :guard-fixnums t))
         (miss (live-site m 7)))
    (assert (= (if replace 0 1) (machine-op-fixnum-mask (live-site m 4))))
    (assert (zerop (machine-op-fixnum-mask miss)))
    (setf (machine-op-fixnum-mask miss) 1
          (aref (machine-function-fixnum-entries m)
                (bb-index (at-site (machine-function-cfg m) 7)))
          (list (first (machine-op-inputs miss))))
    (allocation-must-fail m (machine-function-assignment m))))

;; A nonnegative mask bounds the result even after a bignum helper
;; return. A negative mask can preserve arbitrarily high bits.
(dolist (mask '(-1 0 1023))
  (let* ((core (test-core 2 5 `((1 :constant 2 ,mask) (2 :logand 3 1 2)
                                (3 :svref 4 0 3) (4 :return 4))))
         (machine (build-assigned-machine core 939 1 :target :x64))
         (read (live-site machine 3)))
    (assert (eq :generic-arithmetic (machine-op-opcode (live-site machine 2))))
    (assert (= (if (minusp mask) 0 2) (machine-op-fixnum-mask read)))
    (assert (not (machine-op-in-bounds read)))
    (when (minusp mask)
      (setf (machine-op-fixnum-mask read) 2)
      (allocation-must-fail machine (machine-function-assignment machine)))))

;; OR and XOR can preserve arbitrarily high bits even with a small immediate.
;; Two bounded operands give a fixnum, including after a register copy.
(dolist (kind '(:logior :logxor))
  (dolist (bounded '(nil t))
    (let* ((core (test-core 2 6 `((1 :constant 2 255)
                                  (2 :logand 3 0 2)
                                  (3 ,@(if bounded '(:logand 4 1 2) '(:copy 4 1)))
                                  (4 ,kind 5 3 4) (5 ,kind 5 5 2) (6 :return 5))))
           (machine (build-assigned-machine core 940 1 :target :x64))
           (combine (live-site machine 4)) (mask (live-site machine 5)))
      (if bounded
          (progn
            (assert (eq kind (machine-op-opcode combine)))
            (assert (eq kind (machine-op-opcode mask)))
            (assert (= 510 (machine-op-immediate mask)))
            (let ((saves (move-schedule-numeric-saves (schedule-assignment machine))))
              (assert (not (nth-value 1 (gethash 4 saves)))))
            (emit-assigned-x64 machine))
          (progn
            (assert (eq :generic-arithmetic (machine-op-opcode combine)))
            (assert (= 1 (machine-op-fixnum-mask combine)))
            (assert (= 255 (machine-op-immediate mask)))
            (assert (zerop (machine-op-fixnum-mask mask))))))))

;; A right shift cannot grow a fixnum. With two register operands
;; LOGAND needs both facts unless a bounded mask is encoded directly.
(flet ((proved (kind args imm known)
         (bounded-integer-result-p
          (make-machine-op :opcode :generic-arithmetic :inputs args :immediate imm
                           :source (make-instruction :op kind))
          known)))
  (assert (proved :ash-right '(x) 10 '(x)))
  (assert (not (proved :ash-right '(x) 10 nil)))
  (assert (proved :logand '(x y) nil '(x y)))
  (assert (not (proved :logand '(x y) nil '(x))))
  (assert (proved :logand '(x) -1 '(x)))
  (assert (not (proved :add '(x y) nil '(x y)))))

(dolist (source '((:constant 2 -1) (:copy 2 1)))
  (let* ((core (test-core 2 4 `((1 ,@source) (2 :svref 3 0 2) (3 :return 3))))
         (machine (build-assigned-machine core 928 1 :target :x64))
         (op (live-site machine 2)))
    (assert (= (if (eq :constant (first source)) 2 0) (machine-op-fixnum-mask op)))
    ;; The verifier must reject an invented index fact or a mask on
    ;; the owner, even when the index itself is a known literal.
    (setf (machine-op-fixnum-mask op) (if (eq :constant (first source)) 3 2))
    (allocation-must-fail machine (machine-function-assignment machine))))

(dolist (size '((:array-size 1 0) (:vector-call 1 :length 0) (:copy 1 0)))
  (let* ((core (test-core 1 4
                          `((1 ,@size) (2 :constant 2 0) (3 :label head)
                            (4 :poll) (5 :exit-ge 2 1 done)
                            (6 :constant 3 1) (7 :add 2 2 3) (8 :jump head)
                            (9 :label done) (10 :return 2))))
         (normal (build-assigned-machine core 926 1 :target :x64))
         (osr (build-osr-machine core 926 1 :x64 (register-bank :x64))))
    ;; The initial zero and every backedge prove the counter. Only
    ;; successful size reads, never an arbitrary argument, prove the limit.
    (assert (= (if (eq (first size) :copy) 1 3) (machine-op-fixnum-mask (live-site normal 5))))
    (assert (zerop (machine-op-fixnum-mask (live-site osr 5))))
    (setf (machine-op-fixnum-mask (live-site osr 5)) 3)
    (allocation-must-fail osr (machine-function-assignment osr))))

(let* ((core (test-core 2 5
               '((1 :constant 2 0) (2 :branch-nil 1 vector)
                 (3 :label walk) (4 :branch-nil 0 join) (5 :poll)
                 (6 :cdr 0 0) (7 :constant 3 1) (8 :add 2 2 3) (9 :jump walk)
                 (10 :label vector) (11 :vector-call 2 :length 0)
                 (12 :label join) (13 :constant 3 0) (14 :label count)
                 (15 :poll) (16 :exit-ge 3 2 end) (17 :constant 4 1)
                 (18 :add 3 3 4) (19 :jump count) (20 :label end) (21 :return 3))))
       (plain (build-assigned-machine core 927 1 :target :x64))
       (guarded (build-assigned-machine core 927 1 :target :x64 :guard-fixnums :counters)))
  (let* ((cfg (machine-function-cfg guarded))
         (loops (machine-function-regions guarded))
         (test (machine-op-source (live-site guarded 16)))
         (ranges (analyze-ranges cfg :regions loops :guard-counters t))
         (imports (analyze-ranges cfg :regions loops :guard-counters t
                                  :unknown-entries (mapcar #'natural-loop-header loops))))
    (assert (equal (cons 0 +fix-high+) (second (gethash test (range-analysis-inputs ranges)))))
    (assert (null (range-analysis-checked-arithmetic imports)))
    (assert (null (second (gethash test (range-analysis-inputs imports))))))
  (assert (= 1 (machine-op-fixnum-mask (live-site plain 16))))
  (assert (= 3 (machine-op-fixnum-mask (live-site guarded 16))))
  (let ((op (live-site guarded 8)))
    (assert (eq :guard-add (machine-op-opcode op)))
    (assert (not (machine-op-no-overflow op)))
    (assert (= 3 (machine-op-fixnum-mask op)))))

;; A guard authorizes the successful continuation, never a bypass or
;; an independent OSR import. Both additions can still overflow.
(flet ((compile-guards (ops)
         (build-assigned-machine (test-core 3 4 ops) 925 1 :guard-fixnums t)))
  (let* ((m (compile-guards '((1 :add 3 0 1) (2 :sub 3 3 1) (3 :return 3))))
         (first (live-site m 1)))
    (assert (zerop (machine-op-fixnum-mask first)))
    (assert (= 3 (machine-op-fixnum-mask (live-site m 2))))
    (setf (machine-op-fixnum-mask first) 1)
    (allocation-must-fail m (machine-function-assignment m)))
  (dolist (both '(nil t))
    (let* ((m (compile-guards
               `((1 :branch-nil 2 other) (2 :add 3 0 1) (3 :jump join)
                 (4 :label other) ,(if both '(5 :sub 3 0 1) '(5 :copy 3 0))
                 (6 :label join) (7 :sub 3 3 1) (8 :return 3))))
           (use (live-site m 7)))
      (assert (= (if both 3 0) (machine-op-fixnum-mask use)))
      (unless both
        (setf (machine-op-fixnum-mask use) 3)
        ;; Forge the join facts too. The verifier must check the edge
        ;; from the unchecked arm rather than trusting the annotation.
        (setf (aref (machine-function-fixnum-entries m)
                    (bb-index (at-site (machine-function-cfg m) 7)))
              (machine-op-inputs use))
        (allocation-must-fail m (machine-function-assignment m)))))
  ;; An unchecked assignment replaces Y. Only the earlier result is
  ;; still known to be a fixnum, even though Y has the same home.
  (let ((m (compile-guards '((1 :add 3 0 1) (2 :copy 1 2)
                             (3 :sub 3 3 1) (4 :return 3)))))
    (assert (= 1 (machine-op-fixnum-mask (live-site m 3)))))
  (let* ((core (test-core 3 4 '((1 :add 3 0 1) (2 :label head)
                                (3 :sub 3 3 1) (4 :branch-nil 2 head) (5 :return 3))))
         (normal (build-assigned-machine core 925 1 :guard-fixnums t))
         (osr (build-osr-machine core 925 1 :x64 (register-bank :x64))))
    (assert (= 3 (machine-op-fixnum-mask (live-site normal 3))))
    (assert (zerop (machine-op-fixnum-mask (live-site osr 3))))
    (setf (machine-op-fixnum-mask (live-site osr 3)) 3)
    (allocation-must-fail osr (machine-function-assignment osr))))

;; N >= 2 constrains a fixnum N. Floats can still reach the first SUB.
(flet ((checked (ops)
         (build-assigned-machine (test-core 2 5 ops) 925 1 :target :x64 :guard-fixnums t)))
  (let* ((m (checked '((1 :constant 2 2) (2 :branch-real-ge 0 2 large)
                       (3 :constant 3 1) (4 :add 4 0 3) (5 :return 4)
                       (6 :label large) (7 :constant 2 2) (8 :sub 4 0 2)
                       (9 :constant 2 1) (10 :sub 4 0 2) (11 :return 4))))
         (first (live-site m 8)))
    (assert (machine-op-no-overflow (live-site m 4)))
    (assert (machine-op-no-overflow first))
    (assert (= 2 (machine-op-fixnum-mask first)))
    (assert (machine-op-no-overflow (live-site m 10)))
    (assert (= 3 (machine-op-fixnum-mask (live-site m 10))))
    ;; An alternate entry can bypass the comparison, even when the
    ;; underlying SSA name is unchanged.
    (setf (machine-function-osr-headers m) (list (at-site (machine-function-cfg m) 8)))
    (assert (not (guarded-range-safe-p m first (at-site (machine-function-cfg m) 8))))
    (allocation-must-fail m (machine-function-assignment m)))
  (dolist (ops '(((1 :branch-nil 1 join) (2 :constant 2 2) (3 :branch-real-ge 0 2 join)
                  (4 :return 0) (5 :label join) (6 :constant 2 2) (7 :sub 4 0 2) (8 :return 4))
                 ((1 :constant 2 2) (2 :branch-real-ge 0 2 join) (3 :return 0)
                  (4 :label join) (5 :copy 0 1) (6 :constant 2 2) (7 :sub 4 0 2) (8 :return 4))
                 ((1 :constant 2 2) (2 :branch-real-ge 0 2 join) (3 :return 0)
                  (4 :label join) (5 :constant 2 -3) (6 :add 4 0 2) (7 :sub 4 2 0) (8 :return 4))))
    (let* ((m (checked ops)) (op (live-site m 7)))
      (assert (not (machine-op-no-overflow op)))
      (setf (machine-op-no-overflow op) t)
      (allocation-must-fail m (machine-function-assignment m)))))

(let* ((hot (make-fragment :start 2 :end 4 :weight 5))
       (pieces (list (make-fragment :start 0 :end 2 :weight 1) hot
                     (make-fragment :start 4 :end 6 :weight 1)))
       (bank '((:reg 2) (:reg 3)))
       (occupied (vector nil nil #*001000 #*010001)))
  ;; Cover the hotter fragment even when the first register fits more
  ;; pieces. Keep bank order on a tie, and allow a fully blocked bank.
  (assert (equal '(:reg 3) (partial-family-register pieces bank occupied)))
  (setf (fragment-weight hot) 2)
  (assert (equal '(:reg 2) (partial-family-register pieces bank occupied)))
  (setf (aref occupied 2) #*111111 (aref occupied 3) #*111111)
  (assert (null (partial-family-register pieces bank occupied))))

;; A terminal copy has no demand of its own. Prefer its dying input.
(let* ((*prefer-ties* t)
       (core (test-core 3 6 '((1 :add 3 1 0) (2 :copy 4 3)
                              (3 :sub 5 4 2) (4 :copy 4 5) (5 :return 4))))
       (m (build-assigned-machine core 1 1 :target :x64))
       (plan (machine-function-assignment m)))
  (assert (equal (allocated-inputs m plan 4) (allocated-inputs m plan 5))))

;; A fixnum needed only by copies can be reconstructed even with no
;; registers. Its recovery recipe identifies the defining site.
(let* ((core (test-core 2 5 '((1 :constant 2 17) (2 :copy 3 2)
                              (3 :copy 4 2) (4 :return 3 4))))
       (m (build-live-machine core 1 1 :target :x64))
       (plan (assign-machine m :bank nil)))
  (dolist (id '(2 3))
    (assert (equal '((:immediate 17 1)) (allocated-inputs m plan id))))
  (setf (machine-function-assignment m) plan)
  (emit-assigned-x64 m)
  (setf (second (first (allocated-inputs m plan 2))) 18)
  (allocation-must-fail m plan))

;; Reconstruct a constant in the ABI result register even when the
;; allocator has no free registers. A fourth value still needs homes.
(dolist (tail '(nil (0 0 0)))
  (let* ((core (test-core 1 2 `((1 :constant 1 -9) (2 :return 1 ,@tail))))
         (m (build-assigned-machine core 1 1 :target :x64 :bank nil))
         (plan (machine-function-assignment m)))
    (assert (equal (if tail '(:slot 1) '(:immediate -9 1))
                   (first (allocated-inputs m plan 2))))
    (emit-assigned-x64 m)))

;; The same computed value reaches a return through either arm. Keep
;; its register through the empty blocks and the join.
(let* ((*prefer-ties* t)
       (core (test-core 2 3 '((1 :copy 2 0) (2 :branch-eq 2 1 hit)
                              (3 :jump done) (4 :label hit) (5 :jump done)
                              (6 :label done) (7 :return 2))))
       (m (build-assigned-machine core 1 1 :target :x64))
       (plan (machine-function-assignment m))
       (loc (first (allocated-inputs m plan 2))))
  (assert (eq :reg (first loc)))
  (assert (equal loc (first (allocated-inputs m plan 7))))
  (dolist (b (rest (cfg-blocks (machine-function-cfg m))))
    (dolist (e (bb-outgoing b)) (assert (null (gethash e (assignment-edges plan)))))))

;; Both calls need the copy in the same memory slot across the call: its
;; home, or a spill slot no other value holds. Save it at definition and
;; keep its register for the branch. Losing that store must be caught.
(let* ((*prefer-ties* t)
       (core (test-core 2 5 '((1 :copy 2 0) (2 :branch-eq 2 1 hit)
                              (3 :call 3 6 2) (4 :return 3 2) (5 :label hit)
                              (6 :call 4 7 2) (7 :return 4 2))))
       (m (build-assigned-machine core 1 1 :target :x64))
       (plan (machine-function-assignment m))
       (point (gethash (live-site m 2) (live-plan-positions (machine-function-liveness m))))
       (source (first (allocated-inputs m plan 2)))
       (saved (gethash point (assignment-splits plan))))
  (assert (= 1 (length saved)))
  (assert (equal source (second (first saved))))
  (assert (member (first (first (first saved))) '(:slot :spill)))
  (dolist (edge (bb-outgoing (at-site (machine-function-cfg m) 2)))
    (assert (null (gethash edge (assignment-edges plan)))))
  (remhash point (assignment-splits plan))
  (allocation-must-fail m plan))

;; A branch that only needs the root on one path should keep its
;; store conditional.
(let* ((*prefer-ties* t)
       (core (test-core 2 4 '((1 :copy 2 0) (2 :branch-eq 2 1 hit)
                              (3 :call 3 6 2) (4 :return 3 2)
                              (5 :label hit) (6 :return 2))))
       (m (build-assigned-machine core 1 1 :target :x64))
       (plan (machine-function-assignment m))
       (point (gethash (live-site m 2) (live-plan-positions (machine-function-liveness m)))))
  (assert (null (gethash point (assignment-splits plan))))
  (assert (= 1 (count-if (lambda (e)
                           (find-if (lambda (pair) (member (first (first pair)) '(:slot :spill)))
                                    (gethash e (assignment-edges plan))))
                         (bb-outgoing (at-site (machine-function-cfg m) 2))))))

;; Keeping the copy through a second test that does not use it would
;; duplicate the store at that test's two exits.
(let* ((*prefer-ties* t)
       (core (test-core 2 5 '((1 :copy 2 0) (2 :branch-eq 2 1 skip)
                              (3 :branch-eq 0 1 hit)
                              (4 :call 3 6 2) (5 :return 3 2) (6 :label hit)
                              (7 :call 4 7 2) (8 :return 4 2)
                              (9 :label skip) (10 :return 0))))
       (m (build-assigned-machine core 1 1 :target :x64))
       (plan (machine-function-assignment m)))
  (dolist (edge (bb-outgoing (at-site (machine-function-cfg m) 3)))
    (assert (null (assoc '(:slot 2) (gethash edge (assignment-edges plan)) :test #'equal)))))

;; Copying each sum into the next accumulator must cost no moves.
;; If the old accumulator is also returned, its interval interferes.
(dolist (keep '(nil t))
  (let* ((*prefer-ties* t)
         (core (test-core 3 6 `((1 :add 3 1 0) (2 :copy 4 3)
                                (3 :sub 5 4 2) (4 :copy 4 5) (5 :return 4 ,@(when keep '(1))))))
         (machine (build-assigned-machine core 95 1 :guard-fixnums t))
         (plan (machine-function-assignment machine))
         (lhs (first (allocated-inputs machine plan 1)))
         (sum (first (allocated-inputs machine plan 2)))
         (copy (first (allocated-inputs machine plan 3)))
         (sub (live-site machine 3))
         (point (gethash sub (live-plan-positions (machine-function-liveness machine))))
         (result (assigned-location plan (first (machine-op-outputs sub)) (+ point 2))))
    (assert (and (eq :reg (first sum)) (equal sum copy) (equal copy result)))
    (assert (eq keep (not (equal lhs sum))))
    ;; Verify recovery recipes and all shuffles under register pressure.
    (loop for n from 0 to 3 do
      (let* ((bank (subseq (register-bank :x64) 0 n))
             (before (let ((*prefer-ties* nil)) (assign-machine machine :bank bank)))
             (after (assign-machine machine :bank bank)))
        (assert (<= (assignment-spill-count after) (assignment-spill-count before)))))))

(dolist (target '(:x64 :arm64))
  ;; Two computed results and a repeated primary fit the ABI prefix.
  (let* ((regs (result-registers target))
         (m (prefix-machine target))
         (plan (machine-function-assignment m))
         (fixed (gethash 3 (assignment-fixed plan))))
    (assert (equal (allocated-inputs m plan 3)
                   (loop for r in (list (third regs) (second regs) (third regs))
                         collect (list :reg r))))
    (assert (equal (fixed-transfer-prefix fixed)
                   (list (list (list :reg (first regs)) (list :reg (third regs))))))
    (setf (fixed-transfer-prefix fixed) nil)
    (allocation-must-fail m plan))

  ;; Reconstruct the old operands before committing into home zero.
  ;; Poison cached copies so that a stale stack read cannot pass.
  (let* ((core (test-core 2 3 '((1 :constant 2 63) (2 :logand 0 0 2)
                                (3 :logand 1 1 2) (4 :add 0 0 1) (5 :return 0))))
         (m (build-live-machine core 8 3 :target target))
         (plan (assign-machine m :bank (subseq (register-bank target) 0 1)))
         (recipes (assignment-recipes plan))
         (recipe (gethash '(8 3 4 :before) recipes))
         (inputs (allocated-inputs m plan 4))
         (state (make-hash-table :test #'equal)))
    (assert (and (assoc :reg inputs) (assoc :spill inputs)))
    (setf (gethash '(:slot 0) state) 999
          (gethash (first inputs) state) 14
          (gethash (second inputs) state) 22)
    (assert (equal (stage-tagged-frame recipe state) '((0 14) (1 22))))
    (setf (second (first (frame-recipe-sources recipe))) '(:slot 0))
    (allocation-must-fail m plan))

  ;; Two arms define a new version of home 2. The earlier definition
  ;; reaches neither input and must remain outside the phi component.
  ;; A return can read existing homes directly, so a phi alone creates no demand.
  (dolist (use '(nil t))
    (let* ((core (test-core 3 3 `((1 :branch-eq 0 2 right)
                                  (2 :copy 2 0) (3 :jump join)
                                  (4 :label right) (5 :copy 2 1)
                                  (6 :label join)
                                  ,@(when use '((7 :add 2 2 2)))
                                  (8 :return 2))))
           ;; Phi families only. Copy coalescing may join a source too.
           (*coalesce-copies* nil)
           (m (build-live-machine core 1 1 :target target :guard-fixnums t))
           (plan (assign-machine m))
           (families (allocation-families m))
           (left (first (machine-op-outputs (live-site m 2))))
           (right (first (machine-op-outputs (live-site m 5))))
           (family (find-if (lambda (ranges) (find left ranges :key #'live-interval-name))
                            families)))
      (assert (= 3 (length family)))
      (assert (find right family :key #'live-interval-name))
      (assert (find :phi family :key (lambda (r) (ssa-name-origin (live-interval-name r)))))
      (dolist (arg (list left right))
        (let ((loc (fragment-location (first (gethash arg (assignment-fragments plan))))))
          (if use
              (assert (and (eq :reg (first loc))
                           (equal loc (first (allocated-inputs m plan 7)))))
              (assert (equal loc '(:slot 2))))))))

  ;; Before and after a call share a site but differ in packet depth.
  (let* ((core (test-core 1 2 '((1 :save-call nil 0) (2 :nth-value 1 0) (3 :return 1))))
         (m (build-live-machine core 9 2 :target target)))
    (dolist (fault '(:depth :phase :missing :extra))
      (let* ((plan (assign-machine m))
             (recipes (assignment-recipes plan))
             (before (gethash '(9 2 1 :before) recipes))
             (after (gethash '(9 2 1 :after-call) recipes)))
        (assert (zerop (frame-recipe-depth before)))
        (assert (= 1 (frame-recipe-depth after)))
        (ecase fault
          (:depth (decf (frame-recipe-depth after)))
          (:phase (setf (gethash '(9 2 1 :after-call) recipes) before))
          (:missing (remhash '(9 2 1 :before) recipes))
          (:extra (setf (gethash '(9 3 1 :before) recipes) before)))
        (allocation-must-fail m plan))))

  ;; Six register arguments, a stack word and a fourth return value.
  (let* ((core (test-core 7 8 '((1 :call 7 0 1 0 0 1 1 1 6) (2 :return 7 2 1 6))))
         (m (build-assigned-machine core 1 1 :target target)))
    (dolist (fault '(:prefix :stack :scratch :count :register :result))
      (let* ((plan (assign-machine m))
             (call (gethash 1 (assignment-fixed plan)))
             (ret (gethash 2 (assignment-fixed plan))))
        (ecase fault
          (:prefix (pop (fixed-transfer-prefix call)))
          (:stack (setf (fixed-transfer-tail call) nil))
          (:scratch (setf (fixed-transfer-tail ret) nil))
          (:count (decf (fixed-transfer-count ret)))
          (:register (incf (fixed-transfer-count-register call)))
          (:result (setf (fixed-transfer-result call) nil)))
        (allocation-must-fail m plan))))
  ;; Two bounded inputs, both needed twice, separated by a moving poll.
  ;; A one-register bank must spill. Both sides can use the same slot.
  (let* ((core (test-core 2 5 '((1 :constant 2 63) (2 :logand 0 0 2)
                                (3 :logand 1 1 2) (8 :nil 2) (4 :add 3 0 1)
                                (5 :poll) (6 :sub 4 0 1) (7 :return 3 4))))
         (m (let ((*split-polls* nil) (*select-leaves* nil)) ; force a home barrier at site 8
              (build-live-machine core 1 1 :target target)))
         (bank (register-bank target))
         (one (assign-machine m :bank (subseq bank 0 1)))
         (full (assign-machine m))
         (empty (assign-machine m :bank nil)))
    (let* ((hot (build-assigned-machine core 1 1 :target target))
           (schedule (schedule-assignment hot))
           (saves (gethash 5 (move-schedule-poll-saves schedule)))
           (plan (machine-function-assignment hot))
           (recipe (gethash '(1 1 5 :before) (assignment-recipes plan))))
      (assert (= 3 (length saves)))
      (assert (member (list (list :slot 3) (first (allocated-inputs hot plan 7))) saves :test #'equal))
      (loop for src in (allocated-inputs hot plan 6) for home from 0
            do (assert (member (list (list :slot home) src) saves :test #'equal)))
      (pop (frame-recipe-sources recipe))
      (allocation-must-fail hot plan))
    (let* ((bad (assign-machine m))
           (point (gethash (live-site m 5) (live-plan-positions (machine-function-liveness m))))
           (name (first (machine-op-inputs (live-site m 6)))))
      ;; The unsplit control has no slow-edge register saves.
      (setf (fragment-location (fragment-at bad name point)) (list :reg (first bank)))
      (allocation-must-fail m bad))
    (assert (= 1 (assignment-spill-count one)))
    (assert (= 2 (assignment-spill-count empty)))
    (assert (zerop (assignment-spill-count full)))
    (dolist (id '(4 6))
      (let ((inputs (allocated-inputs m one id)))
        (assert (member '(:spill 0) inputs :test #'equal))
        (assert (member (list :reg (first bank)) inputs :test #'equal)))
      (assert (every (lambda (loc) (eq :reg (first loc))) (allocated-inputs m full id))))
    ;; The incoming edge has to reload both values. Unchanged symbolic
    ;; names alone cannot make either value available in the register.
    (let ((edge (first (bb-incoming (at-site (machine-function-cfg m) 6)))))
      (assert (gethash edge (assignment-edges full)))
      (setf (gethash edge (assignment-edges full)) nil)
      (allocation-must-fail m full))
    (let* ((add (live-site m 4))
           (point (gethash add (live-plan-positions (machine-function-liveness m)))))
      (assert (gethash point (assignment-splits one)))
      (setf (gethash point (assignment-splits one)) nil)
      (allocation-must-fail m one))
    (let* ((op (live-site m 4))
           (point (gethash op (live-plan-positions (machine-function-liveness m))))
           (args (machine-op-inputs op)))
      (setf (fragment-location (fragment-at empty (second args) point))
            (assigned-location empty (first args) point))
      (allocation-must-fail m empty)))

  ;; Successive bounded adds with every value spilled. The second
  ;; sum can reuse a dying operand without shifting the first sum.
  (let* ((core (test-core 3 5 '((1 :constant 3 63) (2 :logand 0 0 3) (3 :logand 1 1 3)
                                (4 :logand 2 2 3) (5 :add 4 0 1) (6 :add 2 1 2)
                                (7 :add 4 4 2) (8 :return 4))))
         ;; Keep the three bounded inputs as the only simultaneous
         ;; spills. An immediate mask needs no separate home.
         (m (let ((*split-arithmetic* nil))
              (build-live-machine core 1 1 :target target)))
         (plan (assign-machine m :bank nil)))
    (assert (= 3 (assignment-spill-count plan)))
    (when (eq target :x64)
      (let ((split (build-live-machine core 1 1 :target target)))
        (assert (= 3 (assignment-spill-count (assign-machine split :bank nil))))))
    (dolist (id '(6 7))
      (let ((edge (first (bb-incoming (at-site (machine-function-cfg m) id)))))
        (assert edge)
        (assert (null (gethash edge (assignment-edges plan)))))))

  ;; Coalesce through a block boundary, reusing the dying operand's
  ;; register for the next arithmetic result.
  (let* ((core (test-core 1 2 '((1 :constant 1 63) (2 :logand 0 0 1)
                                (3 :add 0 0 0) (4 :add 0 0 0) (5 :return 0))))
         (m (let ((*split-arithmetic* nil))
              (build-live-machine core 1 1 :target target)))
         (plan (assign-machine m :bank (list (first (register-bank target)))))
         (edge (first (bb-incoming (at-site (machine-function-cfg m) 4)))))
    (assert (null (gethash edge (assignment-edges plan))))
    (assert (equal (allocated-inputs m plan 3) (allocated-inputs m plan 4)))
    (assert (zerop (assignment-spill-count plan)))))
(format t "Global register assignments, split moves and spill reuse passed.~%")

(defun save-assigned (file machine &optional force-exit return-barriers)
  (with-open-file (out (merge-pathnames file (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
    (write-sequence (emit-assigned-x64 machine :force-exit force-exit :return-barriers return-barriers) out)))

(let* ((core (test-core 1 3 '((1 :symbol 1 0) (2 :fixnum-test 2 0 1 0 4294967294)
                              (3 :branch-nil 2 outside)
                              (4 :symbol 1 0) (5 :fixnum-test 2 0 1 0 4294967293)
                              (6 :branch-nil 2 top)
                              (7 :symbol 1 0) (8 :fixnum-test 2 0 1 0 65535)
                              (9 :branch-nil 2 wide)
                              (10 :constant 1 1) (11 :return 1)
                              (12 :label wide) (13 :constant 1 2) (14 :return 1)
                              (15 :label top) (16 :constant 1 3) (17 :return 1)
                              (18 :label outside) (19 :constant 1 4) (20 :return 1))))
       (m (build-assigned-machine core 939 1 :target :x64))
       (pairs (x64-predicate-branches (machine-function-cfg m) (schedule-assignment m))))
  (assert (eq :tag (fourth (gethash 6 pairs))))
  (save-assigned "WIDE-UNSIGNED" m))

(let* ((ops '((1 :call 2 0 0) (2 :call 3 0 0) (3 :return 0 1 2 3)))
       (machine (build-assigned-machine (test-core 2 16 ops) 927 1)))
  (egcl.abi::save-test "READER-EXIT-T1" 927 1 2 16 ops)
  (with-open-file (out (merge-pathnames "READER-EXIT-T2" (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
    (write-sequence (emit-assigned-x64 machine :reader-layouts '((0 . 7))) out)))

;; Keep both the supplied count and an optional argument across the
;; entry exit, T1 frame resize and a collection in the first caller.
(let* ((ops '((1 :call 4 0 0) (2 :call 5 0 0) (3 :return 3 1 2 5)))
       (core (make-core-function :arity 4 :minimum 2 :homes 16 :operations ops))
       (machine (build-assigned-machine core 928 1 :bank nil)))
  (flet ((save (name bytes)
           (with-open-file (out (merge-pathnames name (pathname (second sb-ext:*posix-argv*)))
                                :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
             (write-sequence bytes out))))
    (save "READER-RANGE-T1" (egcl.abi::emit-baseline 928 1 4 16 ops 2))
    (save "READER-RANGE-T2" (emit-assigned-x64 machine :reader-layouts '((0 . 7))))))

(let ((ops '((1 :constant 1 2) (2 :branch-real-ge 0 1 large)
             (3 :constant 1 1) (4 :add 2 0 1) (5 :return 2)
             (6 :label large) (7 :constant 1 2) (8 :sub 2 0 1) (9 :return 2))))
  (egcl.abi::save-test "REAL-BOUND-T1" 926 1 1 3 ops)
  (save-assigned "REAL-BOUND-T2" (build-assigned-machine (test-core 1 3 ops) 926 1 :guard-fixnums t)))

;; A checked unary offset can return through RAX before framing.
(save-assigned "EARLY-SUB"
               (build-assigned-machine
                (test-core 1 3 '((1 :constant 1 -1073741824) (2 :sub 2 0 1) (3 :return 2)))
                984 1))

;; Subtraction cannot commute its literal to the right.
(save-assigned "LEFT-SUB"
               (build-assigned-machine
                (test-core 1 3 '((1 :constant 1 7) (2 :sub 2 1 0) (3 :return 2)))
                985 1))

;; Check R9 and return R10 through a one-value, six-argument prefix.
(save-assigned "EARLY-SIX"
               (build-assigned-machine
                (test-core 6 7 '((1 :constant 6 -2) (2 :branch-real-ge 4 6 slow)
                                 (3 :return 5) (4 :label slow) (5 :return 1)))
                927 1))

;; The linked branch must retain both its control target and slot 0.
(let* ((form '(2 :branch-real-ge 4 6 slow 0))
       (contract (egcl.abi::core-contract :branch-real-ge)))
  (assert (equal (retarget-branch form 'stub) '(2 :branch-real-ge 4 6 stub 0)))
  (multiple-value-bind (reads dst outputs target failure)
      (egcl.abi::decode-operands contract (cddr form) 7)
    (assert (equal (cddr form)
                   (egcl.abi::encode-operands contract reads dst outputs target failure))))
  (save-assigned "EARLY-LINKED"
                 (build-assigned-machine
                  (test-core 6 7 `((1 :constant 6 -2) ,form
                                   (3 :return 5) (4 :label slow) (5 :return 1)))
                  955 1)))

;; AREF with a linked failure handler is a leaf that keeps registers live.
;; Without a handler its failure must transfer, so it keeps the template.
(dolist (slot '(3 nil))
  (let* ((ops `((1 :aref 2 0 1 ,@(when slot (list slot))) (2 :cons 3 2 0) (3 :return 3 1)))
         (m (build-assigned-machine (test-core 2 4 ops) 960 1 :target :x64))
         (op (live-site m 1)))
    (if slot
        (progn (assert (eq :leaf (machine-op-opcode op)))
               (assert (not (member :all (machine-op-clobbers op))))
               (emit-assigned-x64 m))
        (assert (eq :template (machine-op-opcode op))))))

;; A linked function-cell load is a leaf. It still stores RAX to the
;; result's home first, as the loader requires, and clobbers only RAX.
(let* ((ops '((1 :function 2 7) (2 :cons 3 2 0) (3 :return 3 2)))
       (m (build-assigned-machine (test-core 1 4 ops) 959 1 :target :x64))
       (op (live-site m 1))
       (code (emit-assigned-x64 m)))
  (assert (eq :leaf (machine-op-opcode op)))
  (assert (equal '(:rax) (machine-op-clobbers op)))
  ;; MOV RAX,[RIP+cell] then MOV [RBP-24],RAX with a 32-bit displacement.
  (let ((at (search #(#x48 #x8b #x05) code)))
    (assert at)
    (assert (equalp (subseq code (+ at 7) (+ at 14)) #(#x48 #x89 #x85 #xe8 #xff #xff #xff)))))

;; CONS allocates inline with register operands. Only exhaustion polls,
;; saving the registers of its Before snapshot.
(let* ((ops '((1 :car 2 0 0) (2 :cons 3 2 1) (3 :cons 4 3 0) (4 :return 4 2)))
       (m (build-assigned-machine (test-core 2 5 ops) 958 1 :target :x64))
       (op (live-site m 2)))
  (assert (eq :leaf (machine-op-opcode op)))
  (assert (member :slow-poll (machine-op-clobbers op)))
  (assert (not (member :all (machine-op-clobbers op))))
  (emit-assigned-x64 m))

;; A generic comparison keeps registers live across its cold helper.
;; Only the comparison a frameless prefix enters keeps its template.
(let* ((ops '((1 :constant 2 3) (2 :branch-real-ge 0 1 slow 0)
              (3 :return 0) (4 :label slow) (5 :return 1)))
       (m (build-assigned-machine (test-core 2 3 ops) 956 1 :target :x64))
       (op (live-site m 2)))
  (assert (not (member :all (machine-op-clobbers op))))
  (assert (member :slow-arithmetic (machine-op-clobbers op)))
  (emit-assigned-x64 m))
(let* ((m (build-assigned-machine
           (test-core 6 7 '((1 :constant 6 -2) (2 :branch-real-ge 4 6 slow 0)
                            (3 :return 5) (4 :label slow) (5 :return 1)))
           957 1 :target :x64))
       (op (live-site m 2)))
  (assert (eql 2 (x64-entry-test-id (cfg-core (machine-function-cfg m)))))
  (assert (member :all (machine-op-clobbers op))))

;; The taken edge still needs its literal after a safepoint.
(save-assigned "EARLY-LIVE"
               (build-assigned-machine
                (test-core 1 2 '((10 :constant 1 -2) (20 :branch-real-ge 0 1 slow)
                                 (30 :return 0) (40 :label slow) (50 :poll) (60 :return 1)))
                928 1))

(egcl.abi::save-test "ROOT-CHAR-HANDLER" 975 1 3 3 '((1 :poll) (2 :return 0 1 2)))
(save-assigned "ROOT-CHAR-ACCESS"
               (build-assigned-machine
                (test-core 3 5 '((1 :schar-store 3 0 1 2 0) (2 :schar 4 0 1 1) (3 :return 4)))
                976 1))
(egcl.abi::save-test "ROOT-HANDLER" 961 1 2 2 '((1 :poll) (2 :return 0 1)))
(save-assigned "ROOT-LARGE-READ"
               (build-assigned-machine
                (test-core 2 102 '((1 :svref 101 0 1 0) (2 :return 101))) 962 1))
(let ((ops '((1 :key-call 1 0 0) (2 :return 1))))
  (egcl.abi::save-test "KEY-HASH-T1" 970 1 1 2 ops)
  (save-assigned "KEY-HASH-T2" (build-assigned-machine (test-core 1 2 ops) 971 1)))

(let* ((ops '((1 :key-call 2 0 0) (2 :logand 3 2 1) (3 :constant 4 10)
              (4 :ash-right 5 3 4) (5 :return 5)))
       (m (build-assigned-machine (test-core 2 6 ops) 1130 1 :target :x64 :bank '(8))))
  ;; Only the mask needs a tag check. Even an arbitrary integer mask
  ;; cannot extend the hash, so the shift needs no bignum stub.
  (assert (= 1 (machine-op-fixnum-mask (live-site m 2))))
  (assert (eq :leaf (machine-op-opcode (live-site m 4))))
  (save-assigned "KEY-HASH-INDEX" m))

(save-assigned "ROOT-MIXED-READ"
               (build-assigned-machine
                (test-core 2 4 '((1 :call 2 0 0 1) (2 :svref 3 2 1 0) (3 :return 3)))
                964 1))
(save-assigned "ROOT-LIST"
               (build-assigned-machine
                (test-core 2 5 '((1 :car 2 0 0) (2 :cons 3 2 1)
                                 (3 :call 4 0 1) (4 :return 3 4)))
                1931 1))

;; Slot 63 must survive an ordinary call and a packet call, each of
;; which collects. The caller also polls between those calls.
(save-assigned "ROOT-WIDE"
               (build-assigned-machine
                (test-core 2 64 '((1 :copy 63 1) (2 :call 2 0 0) (3 :poll)
                                  (4 :save-call nil 0 2) (5 :bind-values 3)
                                  (6 :return 63 3)))
                966 1))
;; Force live values into the spill pool across an active poll.
(save-assigned "ROOT-POLL-SPILL"
               (build-assigned-machine
                (test-core 2 6 '((1 :copy 4 1) (2 :copy 5 0) (3 :poll)
                                (4 :copy 2 4) (5 :copy 3 5) (6 :return 2 3)))
                967 1 :bank nil))

;; The last entry input is a count only on a ranged entry. The ordinary
;; argument in the same home cannot justify a tag proof.
(dolist (minimum '(nil 0 2))
  (let* ((core (make-core-function :arity 4 :minimum minimum :homes 6
                                   :operations '((1 :add 4 3 0) (2 :return 4))))
         (machine (build-assigned-machine core 974 1 :target :x64 :guard-fixnums t))
         (entry (cfg-entry (machine-function-cfg machine)))
         (facts (machine-function-fixnum-entries machine))
         (arg (find 3 (bb-parameters entry) :key #'ssa-name-variable)))
    (assert arg)
    (assert (= (if minimum 1 0) (machine-op-fixnum-mask (live-site machine 1))))
    (assert (eq (not (null minimum)) (not (null (member arg (aref facts (bb-index entry)))))))
    (unless minimum
      (push arg (aref facts (bb-index entry)))
      (assert (nth-value 1 (ignore-errors (verify-fixnum-guards machine)))))))

;; Reusing the count home for an argument kills the proof.
(let* ((core (make-core-function :arity 4 :minimum 1 :homes 6
                                 :operations '((1 :copy 3 1) (2 :add 4 3 0) (3 :return 4))))
       (machine (build-assigned-machine core 974 1 :target :x64 :guard-fixnums t)))
  (assert (zerop (machine-op-fixnum-mask (live-site machine 2)))))

;; Exercise all six argument registers and the count across a special
;; read and a moving collection. Expose the placeholders to the test.
(save-assigned "ROOT-RANGED-REGISTERS"
               (build-assigned-machine
                (make-core-function
                 :arity 7 :minimum 0 :homes 10
                 :operations '((1 :copy 7 0) (2 :read-special 8 0) (3 :poll)
                               (4 :return 7 1 2 3 4 5 6 8)))
                975 1))

;; Six arguments use only registers. The seventh comes from the caller's
;; stack. Forward the selected object after both kinds of collection.
(save-assigned "ROOT-OPTIONAL"
               (build-assigned-machine
                (make-core-function
                 :arity 8 :minimum 6 :homes 10
                 :operations '((1 :constant 8 6) (2 :branch-eq 7 8 omitted)
                               (3 :copy 0 6) (4 :label omitted)
                               (5 :call 9 0 1) (6 :poll) (7 :forward-call nil 0 0)))
                968 1))

;; The fifth argument uses an extended register. Keep both its selected
;; value and the tagged count observable across a guard and a moving poll.
(let ((ops '((1 :add 6 0 4) (2 :poll) (3 :return 1 5 6))))
  (egcl.abi::save-test "ROOT-COUNT-T1" 969 1 6 7 ops 4)
  (save-assigned "ROOT-COUNT-T2"
                 (build-assigned-machine
                  (make-core-function :arity 6 :minimum 4 :homes 7 :operations ops)
                  969 1 :guard-fixnums t)))

;; Bit 31 is the last root in the compact return map.
(save-assigned "ROOT-LARGE-LOW"
               (build-assigned-machine
                (test-core 2 102 '((1 :copy 31 1) (2 :call 101 0 0) (3 :return 31 101)
                                   (4 :label done) (5 :return-saved)))
                965 1))
(save-assigned "ROOT-LARGE-CALL"
               (build-assigned-machine
                (test-core 2 102 '((1 :copy 100 1) (2 :call 101 0 0) (3 :return 100 101)))
                963 1))

;; The first call must preserve Y, the second must preserve the first
;; result. The callee evacuates the nursery at each poll in this test.
(egcl.abi::save-test "ROOT-POLL" 929 1 1 1 '((1 :poll) (2 :return 0)))
(save-assigned "ROOT-HASH"
               (build-assigned-machine
                (test-core 1 8 '((1 :key-call 1 0 0) (2 :call 2 0 1)
                                 (3 :poll) (4 :key-call 3 0 0) (5 :return 0 2 3)))
                972 1))
(save-assigned "ROOT-OTHER-KEY"
               (build-assigned-machine
                (test-core 1 8 '((1 :key-call 1 1 0 0) (2 :poll) (3 :return 1)))
                973 1))
(save-assigned "ROOT-CALLER"
               (build-assigned-machine
                (test-core 2 4 '((1 :call 2 0 0) (2 :call 3 0 1) (3 :return 2 3)))
                930 1))

;; A single-value consumer must ignore the second result, including
;; when its following arithmetic guard resumes in T1.
(egcl.abi::save-test "RESULT-PAIR" 934 1 1 2
                     '((1 :poll) (2 :constant 1 99) (3 :return 0 1)))
(let ((ops '((1 :call 2 0 0) (2 :add 3 1 2) (3 :return 3))))
  (egcl.abi::save-test "RESULT-T1" 935 1 2 4 ops)
  (save-assigned "RESULT-GENERIC" (build-assigned-machine (test-core 2 4 ops) 935 1))
  (save-assigned "RESULT-EXIT" (build-assigned-machine (test-core 2 4 ops) 935 1)
                 '(935 1 1 :after-call))
  (let ((*sparse-return-roots* nil))
    (save-assigned "RESULT-DENSE"
                   (build-assigned-machine (test-core 2 4 ops) 935 1 :guard-fixnums t)))
  (save-assigned "RESULT-T2"
                 (build-assigned-machine (test-core 2 4 ops) 935 1 :guard-fixnums t)))

;; The second call has no reachable SSA interval and is not emitted.
(save-assigned "ROOT-DENSE"
               (build-assigned-machine
                (test-core 1 2 '((1 :call 1 0 0) (2 :return 1)
                                 (3 :call 1 0 0) (4 :return 1)))
                932 1))

;; Exercise every six-argument permutation, including cycles through the
;; last register. Register entry must preserve any unallocated arguments.
(let ((regs (loop for r in (argument-registers :x64) collect (list :reg r))))
  (labels ((check (targets)
             (let* ((state (make-hash-table :test #'equal))
                    (moves (loop for dst in targets for i from 0
                                 when dst collect (list dst (list :slot i))))
                    (schedule (make-move-schedule :entry moves)))
               (loop for reg in regs for i from 0 do (setf (gethash reg state) i))
               (assert (x64-register-entry schedule 6))
               (replay-shuffle state (move-schedule-entry schedule))
               (loop for dst in targets for i from 0
                     do (assert (eql i (gethash (or dst (list :slot i)) state))))))
           (permute (prefix remaining)
             (if remaining
                 (dolist (target remaining)
                   (permute (cons target prefix) (remove target remaining)))
                 (check prefix))))
    (permute nil regs)
    (check (list (second regs) nil (sixth regs) nil nil (third regs)))))

;; A call-free leaf needs dense homes only after an arithmetic miss.
(let ((ops '((1 :add 3 0 0) (2 :return 1 3))))
  (egcl.abi::save-test "ROOT-LEAF-T1" 957 1 2 5 ops)
  (save-assigned "ROOT-LEAF-T2"
                 (build-assigned-machine (test-core 2 5 ops) 957 1 :guard-fixnums t)))

;; A failed arithmetic guard resumes in a dense frame before the poll.
(let ((ops '((1 :add 3 0 0) (2 :call 4 0 3) (3 :return 1 4))))
  (egcl.abi::save-test "ROOT-EXIT-T1" 931 1 2 7 ops)
  (save-assigned "ROOT-EXIT-T2"
                 (build-assigned-machine (test-core 2 7 ops) 931 1 :guard-fixnums t)))

;; Keep live values just beyond disp8 reach and at the top of the mask.
;; The holes [1,16) and [17,30) both require a trailing single store.
(let ((ops '((1 :copy 16 1) (2 :copy 30 1) (3 :copy 31 1)
             (4 :add 3 0 0) (5 :call 4 0 3) (6 :return 16 30 31 4))))
  (egcl.abi::save-test "ROOT-WIDE-T1" 933 1 2 32 ops)
  (save-assigned "ROOT-WIDE-T2"
                 (build-assigned-machine (test-core 2 32 ops) 933 1 :guard-fixnums t)))

;; A poll can change the named binding between entry and recursion.
(let* ((ops '((1 :constant 1 1) (2 :branch-real-ge 0 1 again) (3 :return 0)
              (4 :label again) (5 :poll) (6 :constant 1 1) (7 :sub 2 0 1)
              (8 :call 3 0 2) (9 :return 3)))
       (m (build-assigned-machine (test-core 1 4 ops) 1 1 :guard-fixnums t)))
  (egcl.abi::save-test "SELF-T1" 1 1 1 4 ops)
  (egcl.abi::save-test "SELF-OTHER" 2 1 1 3 '((1 :constant 1 2) (2 :add 2 0 1) (3 :return 2)))
  (with-open-file (out (merge-pathnames "SELF-T2" (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
    (write-sequence (emit-assigned-x64 m :self-sites '(8)) out)))

;; The fallthrough proves N < 0, so N + 100 fits. Exercise disp32 and
;; reject the same shortcut if the constant is live or overflow possible.
;; Test both the skipped home store and a register argument.
(flet ((offset-machine (amount live registers)
         (let* ((*register-call-arguments* registers)
                (ops `((1 :constant 1 0) (2 :branch-real-ge 0 1 done)
                       (3 :constant 1 ,amount) (4 :add 2 0 1) (5 :call 3 0 2)
                       (6 :return 3 ,@(when live '(1))) (7 :label done) (8 :return 0)))
                (m (build-assigned-machine (test-core 1 4 ops) 1 1 :guard-fixnums t))
                (schedule (schedule-assignment m))
                (candidates (make-hash-table))
                (forwards (x64-call-forwards m schedule ops '(5) candidates))
                (offsets (x64-argument-offsets m schedule ops candidates)))
           (assert (eq registers (null (gethash 5 forwards))))
           (if (and (= amount 100) (not live))
               (progn
                 (assert (= 200 (second (gethash 5 offsets))))
                 (unless registers (egcl.abi::save-test "OFFSET-T1" 1 1 1 4 ops))
                 (with-open-file (out (merge-pathnames (if registers "OFFSET-REG-T2" "OFFSET-T2")
                                                       (pathname (second sb-ext:*posix-argv*)))
                                      :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
                   (write-sequence (emit-assigned-x64 m :self-sites '(5)) out)))
               (assert (zerop (hash-table-count offsets)))))))
  (dolist (registers '(nil t))
    (offset-machine 100 nil registers)
    (offset-machine 100 t registers)
    (offset-machine -1 nil registers)
    (offset-machine (ash 1 30) nil registers)))

;; Use two additions so only the second operation can overflow for
;; MAX-1 and 1. Both operands still have to be recoverable at that PC.
(let* ((ops '((1 :add 2 0 1) (2 :add 2 2 1) (3 :return 2 1)))
       (kind egcl.abi::+profile-tags+)
       (batch `(:egcl-profile 1 (925 1 1 ,kind 10000 0 (1 400))
                                (925 1 2 ,kind 10000 0 (1 400))))
       (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t)))
       (machine (build-profiled-machine (test-core 2 3 ops) 925 1 snapshot)))
  (assert (equal '((1 :guard-add) (2 :guard-add)) (selected-guards machine)))
  (assert (= 3 (machine-op-fixnum-mask (live-site machine 2))))
  (egcl.abi::save-test "CHAIN-T1" 925 1 2 3 ops)
  (save-assigned "CHAIN-PROVED" machine)
  (setf (machine-op-fixnum-mask (live-site machine 2)) 0)
  (save-assigned "CHAIN-CHECKED" machine))

(loop for bank in '((2 3 6 7 8) nil (2) (12 13 14 2 8) (2 3 6 7 8)) for i from 0
      for *select-leaves* = (plusp i)
      for machine = (build-assigned-machine (test-core 2 5 (list-leaf-ops)) 920 1 :bank bank)
      for schedule = (schedule-assignment machine) do
        (assert (= (if *select-leaves* 6 0) (hash-table-count (move-schedule-leaves schedule))))
        (loop for id from 1 to 6
              do (assert (eq (not *select-leaves*)
                             (not (null (member :all (machine-op-clobbers (live-site machine id))))))))
        (save-assigned (format nil "LEAF-~D" i) machine))

(let* ((base egcl.abi::+first-instance-layout+)
       (ops `((1 :structure 3 (:test nil ((,base nil) (,(1+ base) nil))) 0 1)
              (2 :return 3 0 2))))
  ;; Keep the object and an unrelated argument live across the predicate.
  (loop for bank in '(nil (2) (12 13 14 2 8)) for i from 0
        for machine = (build-assigned-machine (test-core 3 4 ops) 920 1 :bank bank)
        do (assert (eq :leaf (machine-op-opcode (live-site machine 1))))
           (save-assigned (format nil "LAYOUT-TEST-~D" i) machine)))

(let* ((base egcl.abi::+first-instance-layout+)
       (ops `((1 :symbol 1 0) (2 :structure 2 (:test nil ((,base nil))) 0 1)
              (3 :branch-nil 2 miss) (4 :structure 3 (:read 1 ((,base nil))) 0)
              (5 :return 3) (6 :label miss) (7 :nil 3) (8 :return 3))))
  ;; Exercise the SIB byte for R12, a high base register and stack homes.
  (loop for bank in '(nil (12 13 14 2) (13 12 14 2)) for i from 0
        for machine = (build-assigned-machine (test-core 1 4 ops) 921 1 :bank bank)
        for schedule = (schedule-assignment machine)
        for pairs = (x64-predicate-branches (machine-function-cfg machine) schedule) do
          (assert (equal (cdr (gethash 3 pairs)) (list :structure base)))
          (assert (eq :record (gethash 4 (x64-access-proofs machine schedule))))
          (save-assigned (format nil "LAYOUT-BRANCH-~D" i) machine)))

(let ((base egcl.abi::+first-instance-layout+))
  (flet ((reader (variants)
           (build-assigned-machine
            (test-core 2 3 `((1 :structure 2 (:read 1 ,variants) 0)
                             (2 :return 2 0 1)))
            920 1 :bank '(12 13 14 2 8))))
    (let ((machine (reader `((,base nil)))))
      (assert (eq :leaf (machine-op-opcode (live-site machine 1))))
      (save-assigned "LAYOUT-READ" machine))
    (dolist (variants (list `((,base nil) (,(1+ base) nil))
                            `((,base (:field 0 :double)))))
      (assert (not (eq :leaf (machine-op-opcode (live-site (reader variants) 1))))))))

;; A probe can overwrite an argument register before reading the next
;; operand. Force pressure on exactly those registers, with one spare.
(let* ((core (test-core 3 4
                        `((1 :structure 3 (:primary-line nil ((,egcl.abi::+first-instance-layout+ nil))) 0 1 2)
                          (2 :return 3 0 1 2))))
       (machine (build-assigned-machine core 921 1 :bank '(2 6 7 8)))
       (plan (machine-function-assignment machine))
       (inputs (allocated-inputs machine plan 1)))
  (assert (eq :leaf (machine-op-opcode (live-site machine 1))))
  (assert (member '(:reg 8) inputs :test #'equal))
  (assert (not (intersection inputs '((:reg 2) (:reg 6) (:reg 7)) :test #'equal))))

(load "../tests/closures.lisp")
(loop for revision from 2 to 6 do
  (egcl.abi::save-test (format nil "CAPTURE-REV-~D" revision) 541 revision 1 2
                       '((1 :environment 1) (2 :return 1 0))))
(let ((egcl.abi::*profile-t1* t))
  (egcl.abi::save-test "SAMPLE-SAVED" 560 1 2 2 '((1 :save-invoke nil 0 1) (2 :return-saved)))
  (egcl.abi::save-test "SAMPLE-PRIMARY" 561 1 2 3 '((1 :invoke 2 0 1) (2 :return 2))))

(closure-probes
 (lambda (id arity homes ops t1 &optional rest-p)
   (let ((name (format nil "CLOSURE-~D" id)) (minimum (and rest-p 0)))
     (if t1 (egcl.abi::save-test name id 1 arity homes ops minimum rest-p)
         (let ((core (make-core-function :arity arity :homes homes :operations ops
                                         :minimum minimum :rest-p rest-p)))
           (save-assigned name (build-assigned-machine core id 1)))))))

;; Swap the results to make the promotion observable on a saved closure.
(save-assigned "CLOSURE-HOT"
               (build-assigned-machine
                (test-core 1 2 '((1 :environment 1) (2 :poll) (3 :return 0 1))) 541 1))

;; An entry miss must preserve the environment for CLOSURE-541's T1 poll.
(let ((m (build-assigned-machine
          (test-core 1 2 '((1 :environment 1) (2 :poll) (3 :return 1 0))) 541 1)))
  (with-open-file (out (merge-pathnames "CLOSURE-READER" (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
    (write-sequence (emit-assigned-x64 m :reader-layouts '((0 . 7))) out)))

;; A critical edge into the arithmetic block must run its own reloads.
;; The third argument survives collection only through the native frame.
(let* ((ops '((1 :constant 3 127) (2 :logand 0 0 3) (3 :logand 1 1 3)
              (4 :branch-eq 0 1 join) (5 :copy 3 1)
              (6 :label join) (7 :add 3 0 1) (8 :poll)
              (9 :sub 4 0 1) (10 :return 3 4 2)))
       (core (test-core 3 5 ops)))
  (egcl.abi::save-test "ASSIGN-T1" 11 1 3 5 ops)
  (loop for bank in '(nil (14) (12 14) (2 3)) for i from 0
        for machine = (let ((*allocated-tests* nil) (*split-arithmetic* nil))
                        (build-assigned-machine core 11 1 :bank bank))
        for plan = (machine-function-assignment machine) do
          (assert (= (max 0 (- 2 (length bank))) (assignment-spill-count plan)))
          (assert (move-schedule-stubs (schedule-assignment machine)))
          (save-assigned (format nil "ASSIGN-~D" i) machine)
          (save-assigned (format nil "EXIT-~D" i) machine '(11 1 7 :before))))

;; Replaying the call would increment the already committed primary again.
(loop for name in '("PRIMARY" "PACKET")
      for ops in '(((1 :call 0 0 0) (2 :poll) (3 :return 0))
                   ((1 :save-call nil 0 0) (2 :poll) (3 :return-saved)))
      for core = (test-core 1 1 ops)
      do (egcl.abi::save-test (format nil "~A-T1" name) 12 1 1 1 ops)
         (save-assigned (format nil "~A-EXIT" name)
                        (build-assigned-machine core 12 1) '(12 1 1 :after-call)))

;; T1 normally skips the packet restore at this converging return.
;; A forced T2 after-call exit must instead enter that exact restore.
(let ((ops '((1 :function 1 0) (2 :save-invoke nil 1 0)
             (3 :jump join) (4 :label join) (5 :return-saved))))
  (egcl.abi::save-test "JOIN-T1" 12 1 1 2 ops)
  (save-assigned "JOIN-EXIT" (build-assigned-machine (test-core 1 2 ops) 12 1)
                 '(12 1 2 :after-call)))

(let ((ops '((1 :save-invoke nil 0 1) (2 :return-saved))))
  (egcl.abi::save-test "TAIL-ID" 990 1 1 1 '((1 :return 0)))
  (save-assigned "TAIL-FIXED" (build-assigned-machine (test-core 2 2 ops) 989 1))
  (save-assigned "TAIL-RANGED"
                 (build-assigned-machine
                  (make-core-function :arity 4 :minimum 2 :homes 4 :operations ops) 989 1))
  (save-assigned "TAIL-STACK" (build-assigned-machine (test-core 7 7 ops) 989 1))
  (save-assigned "TAIL-WIDE"
                 (build-assigned-machine
                  (test-core 2 2 '((1 :save-invoke nil 0 1 1 1 1 1 1 1)
                                   (2 :return-saved))) 989 1)))

;; The same forwarding through a global function's cell. The marked call
;; jumps when all of its arguments fit in registers.
(loop for (name core) in
      (let ((ops '((1 :forward-call nil 0 1))))
        `(("FIXED" ,(test-core 2 2 ops))
          ("RANGED" ,(make-core-function :arity 4 :minimum 2 :homes 4 :operations ops))
          ("STACK" ,(test-core 7 7 ops))
          ("WIDE" ,(test-core 2 2 '((1 :forward-call nil 0 1 1 1 1 1 1 1))))
          ("PLAIN" ,(test-core 2 2 ops))))
      do (unless (equal name "PLAIN") (setf (core-function-tail-calls core) '(1)))
         (with-open-file (out (merge-pathnames (format nil "NAMED-TAIL-~A-T1" name)
                                               (pathname (second sb-ext:*posix-argv*)))
                              :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
           (write-sequence (emit-core-t1 core 989 1) out))
         (save-assigned (format nil "NAMED-TAIL-~A-T2" name) (build-assigned-machine core 989 1)))

;; Select a chain through the same definition and use a high register.
;; The second subtraction needs the old right operand until it commits.
(let* ((ops '((1 :constant 2 127) (2 :logand 0 0 2) (3 :logand 1 1 2)
              (4 :add 0 0 0) (5 :sub 1 1 0) (6 :add 1 1 1)
              (7 :return 1)))
       (core (test-core 2 3 ops)))
  (egcl.abi::save-test "TIED-T1" 11 1 2 3 ops)
  (loop for bank in '((14) (12 14) nil) for i from 0
        do (save-assigned (format nil "TIED-~D" i) (build-assigned-machine core 11 1 :bank bank))))

;; Keep the four unused arguments in mapped homes through a polling leaf.
(let ((caller (test-core 6 6 '((1 :label head) (2 :exit-ge 0 1 done)
                               (3 :call 0 0 0) (4 :jump head)
                               (5 :label done) (6 :return 0 2 3 4 5))))
      (leaf (test-core 1 2 '((1 :poll) (2 :constant 1 1) (3 :add 0 0 1) (4 :return 0)))))
  (save-assigned "ASSIGN-PRESSURE" (build-assigned-machine caller 1 1 :bank '(12 14)))
  (save-assigned "ASSIGN-POLL" (build-assigned-machine leaf 2 1)))

;; The new sum lives only in a register or spill when the second add
;; exits. T1 reloads it from home four. Keep the optional count across
;; the frame shrink for both the walker and the final return.
(let* ((ops '((1 :constant 4 63) (2 :logand 0 0 4) (3 :logand 1 1 4)
              (4 :add 4 0 1) (5 :add 0 4 1) (6 :poll) (7 :return 0 3 2)))
       (core (make-core-function :arity 4 :minimum 2 :homes 5 :operations ops)))
  (with-open-file (out (merge-pathnames "RANGE-T1" (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
    (write-sequence (egcl.abi::emit-baseline 13 1 4 5 ops 2) out))
  (loop for bank in '(nil (12 14)) for i from 0 do
    (save-assigned (format nil "RANGE-EXIT-~D" i)
                   (build-assigned-machine core 13 1 :bank bank) '(13 1 5 :before))))

;; Both operations overwrite their left operand. The second guard must
;; restore the committed sum and the original third operand on a miss.
(let* ((ops '((1 :add 0 0 1) (2 :sub 0 0 2) (3 :poll) (4 :return 0 3)))
       (core (test-core 4 4 ops)))
  (egcl.abi::save-test "GUARD-T1" 14 1 4 4 ops)
  ;; Exactly 95% fixnum at the first site. The second site is bimorphic.
  (let* ((kind egcl.abi::+profile-tags+)
         (batch `(:egcl-profile 1 (14 1 1 ,kind 10000 20 (1 380))
                                  (14 1 2 ,kind 10000 0 (1 379) (8 21))))
         (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) (constantly t))))
    (dolist (target '(:x64 :arm64))
      (let ((machine (build-profiled-machine core 14 1 snapshot :target target)))
        (assert (equal '((1 :guard-add)) (selected-guards machine)))
        (when (eq target :x64) (save-assigned "GUARD-PROFILE" machine)))
      (assert (null (selected-guards (build-profiled-machine core 14 2 snapshot :target target))))
      (assert (null (selected-guards
                     (build-profiled-machine core 14 1
                       (merge-profile-epoch snapshot nil (constantly t)) :target target))))))
  (loop for bank in '(nil (12) (12 13 14)) for i from 0
        do (save-assigned (format nil "GUARD-~D" i)
                          (build-assigned-machine core 14 1 :bank bank :guard-fixnums t))))

;; Redefine slot zero in the first leaf poll. Both suspended callers
;; use that binding and must enter T1 after the original call commits.
(egcl.abi::save-test "CAPTURE" 501 1 0 1 '((1 :function 0 1) (2 :return 0)))
(egcl.abi::save-test "INVOKE" 502 1 2 3 '((1 :invoke 2 0 1) (2 :return 2)))
(let ((ops '((1 :function 5 0) (2 :invoke 2 5 0 1)
             (3 :cons-ref 3 0 1) (4 :cons 4 2 0) (5 :return 2 3 4))))
  (egcl.abi::save-test "POLL-INVOKE" 503 1 2 6 ops)
  (save-assigned "POLL-INVOKE-T2" (build-assigned-machine (test-core 2 6 ops) 503 1)))

(egcl.abi::save-test "REBIND-LEAF" 1 1 1 2
                     '((1 :poll) (2 :constant 1 1) (3 :add 0 0 1) (4 :return 0)))
(egcl.abi::save-test "REBIND-PRODUCER" 1 1 1 1
                     `((1 :poll) (2 :return ,@(make-list 130 :initial-element 0))))
(egcl.abi::save-test "REBIND-FAIL" 1 1 1 1 '((1 :poll) (2 :numeric-failure)))
(loop for name in '("INNER" "OUTER" "VALUES")
      for id from 15
      for ops in '(((1 :call 0 0 0) (2 :call 0 0 0) (3 :return 0))
                   ((1 :call 0 1 0) (2 :call 0 0 0) (3 :return 0))
                   ((1 :save-call nil 0 0) (2 :poll) (3 :return-saved)))
      do (egcl.abi::save-test (format nil "REBIND-~A-T1" name) id 1 1 1 ops)
         (save-assigned (format nil "REBIND-~A" name)
                        (build-assigned-machine (test-core 1 1 ops) id 1) nil t))

(let ((ops '((1 :save-call nil 0 0) (2 :bind-values 1 2 3 4 5)
             (3 :return 1 2 3 4 5))))
  (egcl.abi::save-test "REBIND-DIRECT-T1" 404 1 1 6 ops)
  ;; A label emits no instructions but forbids carrying raw values across it.
  (let ((delayed (list* (first ops) '(4 :label boundary) (rest ops))))
    (save-assigned "DIRECT-PACKET" (build-assigned-machine (test-core 1 6 delayed) 404 1) nil))
  (save-assigned "DIRECT-PLAIN" (build-assigned-machine (test-core 1 6 ops) 404 1) nil)
  (egcl.abi::save-test "DIRECT-DELAY" 404 1 1 6
                       (list* (first ops) '(4 :poll) (rest ops)))
  (save-assigned "REBIND-DIRECT" (build-assigned-machine (test-core 1 6 ops) 404 1) nil t))
(let* ((ops '((1 :save-call nil 0 0) (2 :bind-values 3 4 5 6 7)
              (3 :return 3 4 5 6 7 1)))
       (core (make-core-function :arity 3 :minimum 1 :homes 8 :operations ops)))
  (with-open-file (out (merge-pathnames "REBIND-RANGE-T1" (pathname (second sb-ext:*posix-argv*)))
                       :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
    (write-sequence (egcl.abi::emit-baseline 407 1 3 8 ops 1) out))
  (save-assigned "REBIND-RANGE" (build-assigned-machine core 407 1) nil t))
(egcl.abi::save-test "DIRECT-ZERO" 405 1 1 1 '((1 :return)))
(egcl.abi::save-test "DIRECT-THREE" 406 1 1 3
                     '((1 :constant 1 2) (2 :constant 2 3) (3 :return 0 1 2)))

;; Equal arguments bypass the only named call. Redefinition must be
;; noticed at the poll itself, even with no subsequent return barrier.
(loop for name in '("POLL" "CONS")
      for id from 18
      for head in '((1 :poll) (1 :cons 2 0 1))
      for ops = (cons head '((2 :branch-eq 0 1 done) (3 :call 0 0 0)
                             (4 :label done) (5 :return 0 2)))
      do (egcl.abi::save-test (format nil "ACTIVE-~A-T1" name) id 1 3 3 ops)
         (save-assigned (format nil "ACTIVE-~A" name)
                        (build-assigned-machine (test-core 3 3 ops) id 1) nil t))

;; T1 owns the lexical target and the cleanup. The assigned middle
;; frame shadows the outer binding and saves the target in a packet.
(egcl.abi::save-test "EXIT-OWNER" 20 1 0 5
  '((1 :constant 1 9) (2 :bind-special 1 0)
    (3 :push-block 0 done) (4 :push-cleanup cleanup)
    (5 :save-call nil 2 0) (6 :begin-cleanup)
    (7 :label cleanup) (8 :poll) (9 :read-special 1 0)
    (10 :constant 2 1) (11 :add 1 1 2) (12 :write-special 1 0)
    (13 :end-cleanup) (14 :pop-target)
    (15 :label done) (16 :bind-values 3 4)
    (17 :read-special 1 0) (18 :unbind-special) (19 :return 3 4 1)))
(egcl.abi::save-test "EXIT-ESCAPE" 21 1 2 3
  '((1 :read-special 2 0) (2 :save-values 2 1) (3 :return-from 0) (4 :return)))
(let ((ops '((1 :constant 1 5) (2 :cons 2 1 1) (3 :bind-special 2 0)
             (4 :save-values 0) (5 :constant 0 0) (6 :constant 2 0)
             (7 :call 1 0 1) (8 :poll) (9 :bind-values 0)
             (10 :call 2 1 0 1) (11 :unbind-special) (12 :return 2))))
  (egcl.abi::save-test "EXIT-SHADOW-T1" 22 1 1 3 ops)
  (save-assigned "EXIT-SHADOW" (build-assigned-machine (test-core 1 3 ops) 22 1) nil t))

(egcl.abi::save-test "REBIND-THROW" 401 1 1 1
  '((1 :poll) (2 :save-values 0 0) (3 :throw 0) (4 :return)))
(let ((ops '((1 :push-catch 0 done) (2 :save-call nil 1 0) (3 :pop-catch)
             (4 :label done) (5 :bind-values 1 2) (6 :return 1 2))))
  (egcl.abi::save-test "REBIND-CATCH-T1" 402 1 1 3 ops)
  (save-assigned "REBIND-CATCH-T2" (build-assigned-machine (test-core 1 3 ops) 402 1) nil t))

(let ((ops '((1 :push-catch 0 done) (2 :push-cleanup cleanup) (3 :save-call nil 1 0)
             (4 :begin-cleanup) (5 :label cleanup) (6 :end-cleanup) (7 :pop-catch)
             (8 :label done) (9 :bind-values 1 2) (10 :return 1 2))))
  (egcl.abi::save-test "REBIND-CLEANUP-T1" 403 1 1 3 ops)
  (save-assigned "REBIND-CLEANUP-T2" (build-assigned-machine (test-core 1 3 ops) 403 1) nil t))

(load "../tests/profile-path.lisp")

;; The leaf's second addition may miss after an observable increment.
;; T1 must continue in the original leaf, unwind through a primary
;; consumer and deliver a packet to the outermost consumer.
(let* ((root (test-core 2 5 '((1 :constant 2 0) (2 :write-special 2 0)
                              (3 :save-call nil 0 0 1) (4 :poll)
                              (5 :bind-values 2 3) (6 :read-special 4 0)
                              (7 :return 2 3 4 1))))
       (middle (test-core 2 3 '((1 :call 2 1 0) (2 :poll) (3 :return 2 1))))
       (leaf (profile-leaf))
       (path (list (list 31 root 3) (list 32 middle 1) (list 33 leaf nil))))
  (multiple-value-bind (caller job) (test-profiled-path leaf :x64)
    (egcl.abi::save-test "PROFILE-CALLER" 131 1 1 3 (core-function-operations caller))
    (save-body (pathname (second sb-ext:*posix-argv*)) "PROFILE-INLINE" (emit-inline-job job)))
  (multiple-value-bind (flat sites) (flatten-inline-path path)
    (let* ((machine (build-assigned-machine flat 31 1 :guard-fixnums t))
           (recipes (assignment-recipes (machine-function-assignment machine)))
           (id (loop for id being the hash-keys of sites using (hash-value frames)
                     when (and (= (length frames) 3)
                               (= (inline-frame-site (third frames)) 5)) return id))
           (frames (gethash id sites))
           (recipe (copy-frame-recipe (gethash (list 31 1 id :before) recipes))))
      (check-inline-recipe frames recipe)
      (incf (frame-recipe-depth recipe))
      (assert (handler-case (progn (check-inline-recipe frames recipe) nil) (error () t)))
      (decf (frame-recipe-depth recipe))
      ;; Drop the outer alias while retaining the leaf's arithmetic inputs.
      (setf (frame-recipe-sources recipe) (remove 1 (frame-recipe-sources recipe) :key #'first))
      (assert (handler-case (progn (check-inline-recipe frames recipe) nil) (error () t)))))
  (flet ((rejected (parent child)
           (assert (handler-case
                       (progn (flatten-inline-path (list (list 31 parent 3)
                                                         (list 32 child nil))) nil)
                     (error () t)))))
    (let ((opaque (copy-core-function root)))
      (setf (core-function-notinline opaque) '(3))
      (rejected opaque middle))
    (rejected root leaf)
    (rejected root (test-core 2 2 '((1 :bind-values 0) (2 :return 0)))))
  (let ((egcl.abi::*profile-t1* t))
    (loop for (id core) in path
          do (save-body (pathname (second sb-ext:*posix-argv*)) (format nil "SAMPLED-~D" id)
                        (emit-core-t1 core id 1))))
  (loop for (id core) in path
        do (egcl.abi::save-test (format nil "PATH-~D" id) id 1
                                (core-function-arity core) (core-function-homes core)
                                (core-function-operations core)))
  (loop for bank in '(nil (12) (12 13 14)) for i from 0
        do (save-body (pathname (second sb-ext:*posix-argv*)) (format nil "PATH-HOT-~D" i)
                      (compile-inline-path path :bank bank))))
(egcl.abi::save-test "PATH-NEW-MIDDLE" 32 2 2 2 '((1 :return 1 0)))
(egcl.abi::save-test "PATH-NEW-LEAF" 33 2 1 1 '((1 :constant 0 42) (2 :return 0)))

(load "../tests/osr.lisp")
(let ((core (packet-loop-core)))
  (loop for bank in '(nil (12) (12 13 14)) for i from 0 do
    (multiple-value-bind (base hot edges) (compile-osr-pair core 41 1 :bank bank)
      (assert (and (= 1 (length edges)) (= 7 (osr-edge-site (first edges)))
                   (= 1 (osr-edge-depth (first edges)))
                   (osr-edge-imports (first edges))))
      (save-body (pathname (second sb-ext:*posix-argv*)) (format nil "OSR-BASE-~D" i) base)
      (save-body (pathname (second sb-ext:*posix-argv*)) (format nil "OSR-HOT-~D" i) hot))))

(egcl.abi::save-test "OSR-REST-CALLER" 52 1 2 6
  (rest-caller-operations))

;; Import both the implicit rest-list builder and the user loop. Exhaust
;; the register bank to move the raw count past a fresh spill suffix.
(multiple-value-bind (base hot edges)
    (compile-osr-pair (local-loop-core "preview/osr-ranged.lisp" 1) 51 1 :bank nil)
  (assert (equal '(0 1) (sort (mapcar #'osr-edge-depth edges) #'<)))
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-REST-BASE" base)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-REST-HOT" hot))

(let ((core (nested-loop-core)))
  (multiple-value-bind (base hot edges) (compile-osr-pair core 42 1)
    (assert (= 2 (length edges)))
    (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-COUNTED-BASE" base)
    (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-COUNTED-HOT" hot)))

(loop for suspended in '(nil t :retry) for id in '(45 46 48)
      for core = (protected-loop-caller suspended)
      do (egcl.abi::save-test (format nil "OSR-CALLER-~D" id) id 1 3 10
                              (core-function-operations core)))
(multiple-value-bind (base hot) (compile-osr-pair (recursive-loop-core) 47 1)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-REC-BASE" base)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-REC-HOT" hot))

(multiple-value-bind (base hot) (compile-osr-pair (local-loop-core) 49 1)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-LOCAL-BASE" base)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-LOCAL-HOT" hot))

(multiple-value-bind (base hot) (compile-osr-pair (local-loop-core "preview/lexical.lisp") 50 1)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-LEXICAL-BASE" base)
  (save-body (pathname (second sb-ext:*posix-argv*)) "OSR-LEXICAL-HOT" hot))

(load "../tests/profile-array.lisp")
(test-array-jobs
 :x64 (lambda (id core machine)
        (egcl.abi::save-test (format nil "ARRAY-BASE-~D" id) id 1 2 2
                             (core-function-operations core))
        (save-assigned (format nil "ARRAY-HOT-~D" id) machine)))

(load "../tests/rotation.lisp")
(egcl.abi::save-test "ROTATE-T1" 220 1 5 7 (core-function-operations (rotation-core)))
(save-assigned "ROTATE-OFF" (rotation-machine :x64 nil))
(save-assigned "ROTATE-ON" (rotation-machine :x64 t))
(egcl.abi::save-test "GROUP-T1" 223 1 5 7 (core-function-operations (group-core)))
(save-assigned "GROUP-T2" (group-machine :x64))
(save-assigned "GROUP-PROFILE" (profiled-group :x64))

;; Returning arithmetic retains the original literal in its snapshot.
;; Out-of-range tagged operands must never be truncated to imm32.
(dolist (value '(-1073741825 -1073741824 -64 0 63 1073741823 1073741824))
  (dolist (kind '(:add :sub))
    (let* ((core (test-core 1 3 `((1 :constant 1 ,value) (2 ,kind 2 0 1 0) (3 :return 2))))
           (machine (build-assigned-machine core 226 1 :target :x64)))
      (dolist (bank '(nil (2) (2 3 6 7)))
        (let* ((plan (assign-machine machine :bank bank))
               (rhs (second (allocated-inputs machine plan 2)))
               (recipe (gethash '(226 1 2 :before) (assignment-recipes plan))))
          (assert (equal rhs (second (assoc 1 (frame-recipe-sources recipe)))))
          (if (<= -1073741824 value 1073741823)
              (assert (equal rhs (list :immediate value 1)))
              (assert (not (eq (first rhs) :immediate)))))))))

;; Both operands disappear from the folded addition. The pre-commit
;; exit still needs both tagged values, including a negative literal.
(let* ((ops '((1 :constant 0 17) (2 :constant 1 -18) (3 :add 0 0 1) (4 :return 0)))
       (core (test-core 0 2 ops)))
  (egcl.abi::save-test "REMAT-T1" 226 1 0 2 ops)
  (dolist (target '(:x64 :arm64))
    (let* ((machine (build-assigned-machine core 226 1 :target target))
           (plan (machine-function-assignment machine))
           (key '(226 1 3 :before))
           (recipe (gethash key (assignment-recipes plan))))
      (assert (equal (frame-recipe-sources recipe)
                     '((0 (:immediate 17 1)) (1 (:immediate -18 2)))))
      (when (eq target :x64) (save-assigned "REMAT-EXIT" machine key))
      (incf (second (second (first (frame-recipe-sources recipe)))))
      (allocation-must-fail machine plan))))

(let* ((ops '((1 :array-size 1 0) (2 :constant 2 0) (3 :constant 3 0)
              (4 :label head) (5 :exit-ge 2 1 done) (6 :poll)
              (7 :copy 6 0) (8 :svref 4 6 2) (9 :add 3 3 4) (10 :constant 5 1)
              (11 :add 2 2 5) (12 :jump head) (13 :label done) (14 :return 3 0)))
       (core (test-core 1 7 ops)))
  (let ((egcl.abi::*machine-target* :x64))
    (flet ((guarded (samples)
             (eq :guard-add (machine-op-opcode (live-site (build-helper-machine core samples) 9)))))
      ;; Sampled sites need a dominant fixnum count.
      (assert (not (guarded nil)))
      (assert (not (guarded #(9 255 255 0 0 0))))
      (assert (not (guarded #(7 400 400 0 0 0))))
      (assert (not (guarded #(9 379 400 0 0 0))))
      (assert (guarded #(9 380 400 0 0 0)))
      ;; A loop never guesses at an unsampled site: a miss would retire
      ;; its warm-up. Sampled evidence still applies.
      (let ((*speculate-unsampled* t))
        (assert (not (guarded nil)))
        (assert (not (guarded #(7 400 400 0 0 0))))
        (assert (guarded #(9 380 400 0 0 0))))))
  ;; A loop-free body guesses fixnum at an unsampled site on a first
  ;; attempt. A row without dominant hits stays generic, and a retry
  ;; (operation 0) guesses at no unsampled site.
  (let ((egcl.abi::*machine-target* :x64) (*speculate-unsampled* t)
        (flat (test-core 1 4 '((2 :constant 2 4) (3 :add 3 0 2 0) (4 :return 3)))))
    (flet ((guarded (samples)
             (eq :guard-add (machine-op-opcode (live-site (build-helper-machine flat samples) 3)))))
      (assert (guarded nil))
      (assert (not (guarded #(3 0 1 0 0 0))))
      (assert (not (guarded #(0 0 0 0 0 0))))
      (assert (guarded #(3 400 400 0 0 0)))))
  (let ((egcl.abi::*machine-target* :x64))
    (flet ((mixed (samples)
             (let* ((m (build-helper-machine core samples))
                    (schedule (schedule-assignment m)))
               (assigned-leaf-mixed-add (gethash 9 (move-schedule-leaves schedule))))))
      (assert (not (mixed #(9 0 31 31 0 0))))
      (assert (not (mixed #(9 0 32 7 0 0))))
      (assert (not (mixed #(7 0 32 8 0 0))))
      (assert (mixed #(9 0 32 8 0 0)))
      (assert (mixed #(7 0 32 0 0 0 9 0 200 150 0 0)))))
  ;; A second read still needs the temporary, even if the first read
  ;; could use the original base register.
  (let* ((twice (loop for form in (append (subseq ops 0 8) (nthcdr 7 ops))
                      for id from 1 collect (cons id (rest form))))
         (m (build-assigned-machine (test-core 1 7 twice) 954 1
                                    :target :x64 :guard-fixnums :helper)))
    (assert (eq :vector-read (machine-op-opcode (live-site m 8))))
    (assert (null (machine-op-outputs (live-site m 8))))
    (assert (machine-op-outputs (live-site m 9)))
    (emit-assigned-x64 m)
    (assert (zerop (hash-table-count (x64-vector-forwards m (schedule-assignment m) twice)))))
  (let ((egcl.abi::*machine-target* :x64))
    (egcl.abi::save-test "MIXED-BASE" 1 1 1 7 ops)
    (save-assigned "MIXED-HOT" (build-helper-machine core #(9 0 400 300 0 0))))
  (egcl.abi::save-test "SV-ENTRY-BASE" 954 1 1 7 ops)
  (dolist (bank (list (register-bank :x64) nil))
    (let* ((m (build-assigned-machine core 954 1 :target :x64 :guard-fixnums :helper :bank bank))
           (read (live-site m 8))
           (schedule (schedule-assignment m))
           (pairs (x64-vector-forwards m schedule ops)))
      (if bank
          (progn
            (assert (eq :omit (gethash (live-site m 7) pairs)))
            (assert (eq :reg (first (gethash read pairs))))
            ;; A split move can overwrite the forwarded source.
            (setf (gethash 8 (move-schedule-before schedule)) t)
            (assert (zerop (hash-table-count (x64-vector-forwards m schedule ops)))))
          (assert (zerop (hash-table-count pairs))))
      (assert (equal (machine-function-entry-checks m) '((0 . 0))))
      (assert (eq (machine-op-opcode read) :vector-read))
      (save-assigned (if bank "SV-ENTRY-HOT" "SV-ENTRY-SPILL") m)
      (setf (machine-function-entry-checks m) nil)
      (allocation-must-fail m (machine-function-assignment m)))))

(egcl.abi::save-test "ENTRY-BASE" 227 1 4 10 (core-function-operations (entry-core)))
(save-assigned "ENTRY-SCALAR" (entry-machine :x64 nil))
(let ((*prefer-ties* t))
  (save-assigned "ENTRY-GROUP" (entry-machine :x64 t)))
(save-assigned "ENTRY-HIGH" (attach-assignment (entry-machine :x64 t) '(13 14 12 10)))
(save-assigned "ENTRY-SPILL" (attach-assignment (entry-machine :x64 t) nil))

(let* ((a '(:reg 2)) (b '(:reg 3)) (c '(:reg 6))
       (recipe (make-frame-recipe :sources (list (list 0 a) (list 1 b) (list 2 c)))))
  (flet ((result (target op dst lhs rhs)
           (multiple-value-list (guard-result-register target op dst lhs rhs recipe))))
    (dolist (target '(:x64 :s390x :arm64 :aarch64))
      (assert (equal '(2 :left) (result target :guard-sub a a b)))
      (assert (equal '(3 :right) (result target :guard-add b a b)))
      (assert (equal '(0) (result target :guard-add a a a)))
      (assert (equal '(0) (result target :guard-add c a b))))
    ;; Only two-operand machines refuse to overwrite SUB's right input.
    (dolist (target '(:x64 :s390x))
      (assert (equal '(0) (result target :guard-sub b a b))))
    (dolist (target '(:arm64 :aarch64))
      (assert (equal '(3 :right) (result target :guard-sub b a b))))))

(egcl.abi::save-test "EXTREME-T1" 232 1 3 4 (core-function-operations (extreme-core)))
(save-assigned "EXTREME-T2" (extreme-machine :x64))

(egcl.abi::save-test "BOUND-T1" 234 1 3 4 (core-function-operations (changing-bound-core)))
(save-assigned "BOUND-T2" (changing-bound-machine :x64))

(dolist (packet '(nil t))
  (let ((path (branching-path packet)))
    (loop for (id core) in path unless (and packet (= id 340))
          do (egcl.abi::save-test (format nil "BRANCH-~D" id) id 1
                                  (core-function-arity core) (core-function-homes core)
                                  (core-function-operations core)))
    (save-body (pathname (second sb-ext:*posix-argv*)) (format nil "BRANCH-HOT-~D" (caar path))
               (compile-inline-path path))))
(egcl.abi::save-test "BRANCH-NEW" 340 2 3 3 '((1 :return 2 1)))

;; The two operands compete before the branch. Swapping the hot arm
;; must swap the spill even with identical static use counts.
(egcl.abi::save-test "WEIGHT-T1" 360 1 2 4 (core-function-operations (pressure-core)))
(dolist (target '(:x64 :arm64))
  (dolist (hot '(1 0))
    (let* ((m (pressure-machine target hot))
           (inputs (allocated-inputs m (machine-function-assignment m) 1)))
      (flet ((weight (site)
               (let ((b (at-site (machine-function-cfg m) site)))
                 (live-block-weight (aref (live-plan-blocks (machine-function-liveness m))
                                          (bb-index b))))))
        (assert (eq :reg (first (nth hot inputs))))
        (assert (eq :spill (first (nth (- 1 hot) inputs))))
        (assert (= 1001 (weight 1) (weight 9)))
        (assert (= (weight 3) (if (zerop hot) 1001 1)))
        (assert (= (weight 7) (if (zerop hot) 1 1001))))
      (when (eq target :x64) (save-assigned (format nil "WEIGHT-~D" hot) m)))))

(let ((core (product-core)))
  (egcl.abi::save-test "PRODUCT-T1" 397 1 2 3 (core-function-operations core))
  (save-assigned "PRODUCT-T2" (build-assigned-machine core 397 1)))

(let ((core (u16le-core)))
  (egcl.abi::save-test "U16LE-T1" 399 1 2 3 (core-function-operations core))
  (save-assigned "U16LE-T2" (build-assigned-machine core 399 1)))

(let ((core (right-shift-core)))
  (egcl.abi::save-test "SHIFT-T1" 395 1 2 3 (core-function-operations core))
  (save-assigned "SHIFT-T2" (build-assigned-machine core 395 1)))

;; A tagged mask must fit a signed 32-bit immediate. Just outside
;; either boundary the helper and fast path still need both operands.
(loop for mask in '(-1073741825 -1073741824 -65 -64 0 63 64 1023 1073741823 1073741824)
      for id from 1120
      for core = (test-core 2 4 `((1 :constant 2 ,mask) (2 :logand 3 0 2)
                                  (3 :return 3 0 1)))
      for machine = (build-assigned-machine core id 1 :bank '(2 3 6 7 8))
      for selected = (live-site machine 2)
      for fits = (typep mask '(signed-byte 31)) do
        (assert (eq :generic-arithmetic (machine-op-opcode selected)))
        (assert (eql (and fits mask) (machine-op-immediate selected)))
        (assert (= (if fits 1 2) (length (machine-op-inputs selected))))
        (save-assigned (format nil "MASK-IMMEDIATE-~D" mask) machine))

;; Masking alone leaves a possible fixnum overflow on adding one.
;; A right shift by one proves enough headroom for an unchecked ADD.
(let* ((core (test-core 1 4 `((1 :constant 1 ,+fix-high+) (2 :logand 2 0 1)
                              (3 :constant 1 1) (4 :ash-right 3 2 1)
                              (5 :add 3 3 1) (6 :return 3))))
       (machine (build-assigned-machine core 1140 1)))
  (assert (eq :add (machine-op-opcode (live-site machine 5))))
  (save-assigned "SHIFT-BOUNDED" machine))

;; A shift of a tagged integer needs no overflow branch precisely
;; when the full input interval fits, including the negative endpoint.
(let ((lo (ash +fix-low+ -8)) (hi (ash +fix-high+ -8)))
  (assert (= 8 (product-left-shift (cons lo hi) '(256 . 256))))
  (assert (not (product-left-shift (cons (1- lo) hi) '(256 . 256))))
  (assert (not (product-left-shift (cons lo (1+ hi)) '(256 . 256))))
  (dolist (factor '(nil (0 . 0) (3 . 3) (-2 . -2) (2 . 4)))
    (assert (not (product-left-shift '(0 . 255) factor)))))

(dolist (mask '(255 -1))
  (let* ((core (test-core 1 5 `((1 :constant 1 ,mask) (2 :logand 2 0 1)
                                (3 :constant 3 256) (4 :rational-product 4 2 3)
                                (5 :return 4 0))))
         (machine (build-assigned-machine core (if (plusp mask) 1141 1142) 1 :target :x64))
         (op (live-site machine 4)))
    (if (plusp mask)
        (progn
          (assert (eq :leaf (machine-op-opcode op)))
          (assert (= 8 (machine-op-immediate op)))
          (save-assigned "SHIFT-LEFT-BOUNDED" machine))
        ;; An unbounded product takes the checked fixnum path and the
        ;; out-of-line numeric helper.
        (assert (eq :generic-arithmetic (machine-op-opcode op))))))

(let* ((egcl.abi::*machine-target* :x64)
       (core (test-core 4 6 '((1 :label head) (2 :poll) (3 :exit-ge 2 3 end)
                              (4 :aref 4 0 2) (5 :store 5 1 2 4) (6 :store 5 0 2 3)
                              (7 :jump head) (8 :label end) (9 :return 2))))
       (m (build-helper-machine core #(4 0 400 400 0 0 5 0 400 400 0 0 6 0 400 400 0 0))))
  ;; Two distinct layout guards still require all local index checks.
  (assert (eq :guard-aref (machine-op-opcode (live-site m 4))))
  (dolist (site '(5 6))
    (let ((op (live-site m site)))
      (assert (eq :guard-vector-store (machine-op-opcode op)))
      (assert (entry-vector-layout-p m op :vector))
      (assert (not (entry-vector-layout-p m op :octets)))))
  (assert (= 2 (length (machine-function-entry-checks m))))
  (emit-assigned-x64 m))

(let* ((core (test-core 1 5 '((1 :constant 1 255) (2 :logand 2 0 1)
                              (3 :constant 3 2) (4 :integer-product 4 2 3)
                              (5 :return 4 2))))
       (m (build-assigned-machine core 939 1 :target :x64 :bank '(13 12))))
  ;; The masked input stays live. R13 as a base requires disp8 even
  ;; for zero displacement and R12 as an index requires REX.X.
  (save-assigned "SHIFT-LIVE" m))

(let* ((core (test-core 2 5 '((1 :constant 2 255) (2 :logand 3 0 2)
                              (3 :try-ash 4 3 1) (4 :return 4))))
       (m (build-assigned-machine core 939 1 :target :x64)))
  (assert (eql 54 (machine-op-interval-proof (live-site m 3))))
  (save-assigned "SHIFT-BYTE" m))

(let ((egcl.abi::*machine-target* :x64))
  ;; A mutable field feeds a variable shift through a copy. Checking
  ;; this load does not prove anything about a second load of the slot.
  (dolist (variant '(nil :other :layout :wide :signed))
    (let* ((ops `((1 :field-inline 2 (0 (:read 1 ((7 nil)))) 0)
                  (2 :field-inline 3 (0 (:read 1 ((7 nil)))) 0)
                  (3 :constant 4 ,(if (eq variant :wide) 63 31)) (4 :logand 5 1 4)
                  (5 :constant 6 0) (6 :sub 7 6 5) (7 :copy 8 3)
                  (8 :try-ash 9 8 7)
                  (9 :field-inline 10 (1 (:write ,(if (eq variant :other) 2 1)
                                                ((,(if (eq variant :layout) 8 7)
                                                  (,(if (eq variant :signed) -1 0) 4294967295))))) 9 0)
                  (10 :return 10 2)))
           (m (build-helper-machine (test-core 2 11 ops) #())))
      (assert (null (checked-field-bounds (machine-op-immediate (live-site m 1)))))
      ;; A possible count of -63 retains the general probe. The
      ;; dividend alone proves only 30 bits of left-shift headroom.
      (assert (equal (machine-op-interval-proof (live-site m 8))
                     (case variant ((nil) '(:right 0)) (:wide 30))))))
  ;; A small field starts the induction. The comparison consumes a
  ;; temporary, while the shift and update use the original counter.
  (dolist (variant '(nil :different-field :different-layout :wide :negative :unknown :osr))
    (let* ((ops `((1 :field-inline 2 (0 (:read 1 ((7 nil)))) 0)
                  (2 :constant 3 255) (3 :logand 4 1 3)
                  (4 :label head) (5 :poll) (6 :copy 5 2)
                  (7 :constant 6 ,(if (eq variant :wide) 56 32))
                  (8 :branch-real-ge 5 ,(if (eq variant :unknown) 1 6) done)
                  (9 :try-ash 7 4 2) (10 :constant 8 ,(if (eq variant :negative) -1 8))
                  (11 :add 2 2 8) (12 :jump head) (13 :label done)
                  (14 :field-inline 7 (1 (:write ,(if (eq variant :different-field) 2 1)
                                                 ((,(if (eq variant :different-layout) 8 7) (0 32))))) 2 0)
                  (15 :return 7)))
           (m (build-helper-machine (test-core 2 9 ops) #(11 400 400 0 0 0)))
           (cfg (machine-function-cfg m))
           (seed (live-site m 1))
           (shift (live-site m 9)))
      (assert (eq (null (checked-field-bounds (machine-op-immediate seed)))
                  (not (null (member variant '(:different-field :different-layout))))))
      (if (eq variant :osr)
          (let* ((regions (machine-function-regions m))
                 (analysis (analyze-ranges cfg :regions regions
                                           :unknown-entries (list (natural-loop-header (first regions))))))
            (assert (null (second (gethash (range-site cfg 9) (range-analysis-inputs analysis))))))
          (assert (eql (if variant 54 :left) (machine-op-interval-proof shift)))))))

;; A successful indexed access makes a unit increment safe. A checked
;; field read also covers the zero-trip path to the final writer.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (variant '(nil :unsampled :different-slot :unrelated-update))
    (let* ((ops `((1 :field-inline 3 (0 (:read 1 ((7 nil)))) 0)
                  (2 :label head) (3 :poll) (4 :branch-nil 2 done)
                  (5 :aref 4 1 3) (6 :constant 5 1)
                  ,(if (eq variant :unrelated-update) '(7 :copy 3 2) '(7 :add 3 3 5))
                  (8 :jump head) (9 :label done)
                  (10 :field-inline 6 (1 (:write ,(if (eq variant :different-slot) 2 1)
                                                 ((7 (0 ,+fix-high+))))) 3 0)
                  (11 :return 6)))
           (m (build-helper-machine (test-core 3 7 ops)
                                    (unless (eq variant :unsampled) #(5 400 400 0 0 0))))
           (seed (live-site m 1)))
      (assert (equal (checked-field-bounds (machine-op-immediate seed))
                     (unless (member variant '(:different-slot :unsampled)) (list 0 +fix-high+))))
      (assert (eq (null variant) (eq :range (machine-op-interval-proof (live-site m 10))))))))

(let* ((egcl.abi::*machine-target* :x64)
       (m (build-helper-machine (shifted-loop-core nil) #(14 400 400 0 0 0)))
       (shift (live-site m 14)))
  (assert (eq (machine-op-opcode shift) :leaf))
  (assert (eql 1 (machine-op-immediate shift)))
  (save-assigned "SHIFT-LOOP" m))

(let ((egcl.abi::*machine-target* :x64))
  (flet ((scaled (n samples)
           (build-helper-machine
            (test-core 1 3 `((1 :constant 1 ,n)
                             (2 :rational-product 2 0 1) (3 :return 2))) samples)))
    (let* ((machine (scaled -3 #(2 380 400 0 0 0))) (op (live-site machine 2)))
      (assert (eq :guard-product (machine-op-opcode op)))
      (assert (= -3 (machine-op-immediate op)))
      (emit-assigned-x64 machine))
    (dolist (machine (list (scaled 3 #(2 379 400 0 0 0))
                           (scaled 3 #(2 0 400 0 0 0))
                           (scaled #x80000000 #(2 400 400 0 0 0))))
      (assert (eq :generic-arithmetic (machine-op-opcode (live-site machine 2)))))))

;; Only a guarded product excludes bignums on the normal edge.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (hot '(nil t))
    (let* ((ops `((1 :symbol 1 0) (2 :fixnum-test 2 0 1 0 ,+fix-high+)
                  (3 :branch-nil 2 done) (4 :constant 3 2) (5 :integer-product 4 0 3)
                  (6 :fixnum-test 2 4 1 0 ,+fix-high+) (7 :label done) (8 :return 2)))
           (m (build-helper-machine (test-core 1 5 ops) (if hot #(5 400 400 0 0 0) #()))))
      (assert (eq (if hot :guard-product :generic-arithmetic) (machine-op-opcode (live-site m 5))))
      (assert (eq (if hot :range nil) (machine-op-interval-proof (live-site m 6)))))))

;; A successful byte store proves its index and value. A general
;; vector store proves only the index. Both still check the bounds.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (octets '(nil t))
    (let* ((ops '((1 :label head) (2 :poll) (3 :copy 3 1) (4 :copy 4 2)
                  (5 :store 5 0 3 4) (6 :store 6 0 1 2) (7 :add 7 1 2)
                  (8 :branch-nil 7 head) (9 :return 7)))
           (other (if octets 0 400))
           (hits (- 400 other))
           (m (build-helper-machine (test-core 3 8 ops)
                                    (vector 5 hits 400 other 0 0 6 hits 400 other 0 0 7 400 400 0 0 0))))
      (assert (eq (if octets :guard-octet-store :guard-vector-store)
                  (machine-op-opcode (live-site m 5))))
      (assert (zerop (machine-op-fixnum-mask (live-site m 5))))
      (assert (= 2 (machine-op-fixnum-mask (live-site m 6))))
      (assert (= (if octets 3 1) (machine-op-fixnum-mask (live-site m 7))))
      (emit-assigned-x64 m)
      (setf (machine-op-fixnum-mask (live-site m 5)) 2)
      (allocation-must-fail m (machine-function-assignment m))))
  ;; A guard on one snapshot proves a sibling copy made before
  ;; the check, even when the original home has been overwritten.
  (dolist (same '(nil t))
    (let* ((ops `((1 :copy 3 0) (2 :copy 4 ,(if same 0 1)) (3 :copy 0 2)
                  (4 :add 5 4 2) (5 :jump next) (6 :label next)
                  (7 :sub 6 3 5) (8 :return 6)))
           (m (build-assigned-machine (test-core 3 7 ops) 925 1 :target :x64 :guard-fixnums t)))
      (assert (= (if same 3 2) (machine-op-fixnum-mask (live-site m 7))))
      (unless same
        (setf (machine-op-fixnum-mask (live-site m 7)) 3)
        (allocation-must-fail m (machine-function-assignment m)))))
  ;; Follow the copied predicate on the successful edge only. A
  ;; fallthrough can establish fixnums even when the result is zero.
  (let* ((ops '((1 :copy 2 0) (2 :try-ash 3 2 1) (3 :copy 4 3)
                (4 :branch-nil 4 miss) (5 :add 5 0 1) (6 :add 6 5 4) (7 :return 6)
                (8 :label miss) (9 :add 6 0 1) (10 :return 6)))
         (m (build-assigned-machine (test-core 2 7 ops) 925 1 :target :x64 :guard-fixnums t)))
    (assert (= 3 (machine-op-fixnum-mask (live-site m 5))))
    (assert (= 3 (machine-op-fixnum-mask (live-site m 6))))
    (assert (zerop (machine-op-fixnum-mask (live-site m 9))))
    (setf (machine-op-fixnum-mask (live-site m 9)) 3)
    (allocation-must-fail m (machine-function-assignment m))))

;; Exercise the assigned vector barrier with an arbitrary incoming
;; value and with a proved immediate replacing a possible pointer.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (known '(nil t))
    (let* ((ops `((1 :constant 3 #xfffff) (2 :logand 4 1 3)
                  ,@(when known '((3 :logand 2 2 3)))
                  (4 :store 5 0 4 2) (5 :return 5)))
           (name (if known "VECTOR-FIXNUM" "VECTOR-WRITE"))
           (machine (build-helper-machine (test-core 3 6 ops) #(4 0 400 400 0 0)))
           (op (live-site machine 4)))
      (assert (eq :guard-vector-store (machine-op-opcode op)))
      (assert (eq (and known :tag) (machine-op-interval-proof op)))
      (assert (not (member :fixed (machine-op-clobbers op))))
      (egcl.abi::save-test name 1 1 3 6 ops)
      (save-assigned (concatenate 'string name "-T2") machine))))

(let* ((egcl.abi::*machine-target* :x64)
       (ops '((1 :constant 3 511) (2 :logand 4 1 3)
              (3 :label head) (4 :poll) (5 :store 5 0 4 2)
              (6 :logand 4 4 3) (7 :branch-nil 0 head) (8 :return 5)))
       (m (build-helper-machine (test-core 3 6 ops) #(5 0 400 400 0 0))))
  (assert (eq :vector-write (machine-op-opcode (live-site m 5))))
  (assert (equal '((0 :vector 512 5)) (machine-function-entry-checks m)))
  (egcl.abi::save-test "VECTOR-WRAPPED" 1 1 3 6 ops)
  (save-assigned "VECTOR-WRAPPED-T2" m)
  (setf (third (first (machine-function-entry-checks m))) 511)
  (allocation-must-fail m (machine-function-assignment m)))

;; A single conditional subtraction need not implement MOD. With a
;; wide input the upper endpoint can exceed the subtracted constant.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (case '((15 7) (39 8) (263 64)))
    (let* ((ops `((1 :label head) (2 :poll)
                  (3 :word-inline 3 (0 (:conditional-sub 2 7 8) #((0 ,(first case)))) 1)
                  (4 :aref 4 0 3) (5 :copy 5 3) (6 :store 6 0 5 2)
                  (7 :branch-nil 4 head) (8 :return 4)))
           (m (build-helper-machine (test-core 3 7 ops) #(4 0 400 400 0 0 6 0 400 400 0 0))))
      (assert (eq :vector-read (machine-op-opcode (live-site m 4))))
      (assert (eq :vector-write (machine-op-opcode (live-site m 6))))
      (assert (= (1+ (second case)) (third (first (machine-function-entry-checks m))))))))

;; A byte-store sample guards the write itself. Other layouts and
;; insufficient samples keep the ordinary checked array writer.
(let* ((ops '((1 :store 3 0 1 2) (2 :return 3)))
       (core (test-core 3 4 ops)))
  (flet ((select-store (samples)
           (multiple-value-bind (cfg loops) (build-loop-ssa core 1856 1)
             (assign-helper-cfg cfg loops samples))))
    (let ((hot (select-store #(1 380 400 0 0 0))))
      (assert (eq :guard-octet-store (machine-op-opcode (live-site hot 1))))
      (assert (null (machine-op-interval-proof (live-site hot 1))))
      (egcl.abi::save-test "BYTE-WRITE" 1856 1 3 4 ops)
      (save-assigned "BYTE-WRITE-T2" hot))
    (dolist (profile '(nil #(1 0 400 0 0 400) #(1 379 400 0 0 0) #(1 0 400 400 0 0) #(1 24 24 0 0 0)))
      (assert (eq :template (machine-op-opcode (live-site (select-store profile) 1)))))))

;; A sampled layout says nothing about the value. Only the result
;; of the first mask fits in a byte for every possible integer input.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (mask '(255 256 -1))
    (let* ((ops `((1 :constant 3 ,mask) (2 :logand 4 2 3)
                  (3 :store 5 0 1 4) (4 :return 5)))
           (m (build-helper-machine (test-core 3 6 ops) #(3 400 400 0 0 0)))
           (store (live-site m 3)))
      (assert (eq :guard-octet-store (machine-op-opcode store)))
      (assert (eq (if (= mask 255) :range nil) (machine-op-interval-proof store)))
      (when (= mask 255)
        (egcl.abi::save-test "BYTE-MASK" 1 1 3 6 ops)
        (save-assigned "BYTE-MASK-T2" m)))))

;; With both tags known, only the unsigned length comparison links
;; the store to its outlined recovery code. Keep a later resume site.
(let* ((ops '((1 :constant 2 255) (2 :logand 3 1 2) (3 :constant 4 1)
              (4 :store 5 0 4 3) (5 :constant 6 1) (6 :add 7 5 6) (7 :return 7)))
       (m (build-helper-machine (test-core 2 8 ops) #(4 400 400 0 0 0 6 400 400 0 0 0)))
       (store (live-site m 4)))
  (assert (eq :guard-octet-store (machine-op-opcode store)))
  (assert (eq :range (machine-op-interval-proof store)))
  (assert (= 2 (machine-op-fixnum-mask store)))
  (egcl.abi::save-test "BYTE-KNOWN" 1 1 2 8 ops)
  (save-assigned "BYTE-KNOWN-T2" m))

;; The cold helper must preserve the dividend and a live neighbour.
(loop for count in '(0 1 10 62 63 64 -1) for id from 1100
      for core = (test-core 2 4 `((1 :constant 2 ,count) (2 :ash-right 3 0 2)
                                  (3 :return 3 0 1)))
      for machine = (build-assigned-machine core id 1 :bank '(2 3 6 7 8))
      for selected = (live-site machine 2) do
        (if (<= 0 count 62)
            (progn
              (assert (eq :generic-arithmetic (machine-op-opcode selected)))
              (assert (eql count (machine-op-immediate selected)))
              (assert (= 1 (length (machine-op-inputs selected)))))
            (assert (eq :template (machine-op-opcode selected))))
        (save-assigned (format nil "SHIFT-IMMEDIATE-~D" count) machine))

;; A fixnum count can still exceed the machine shift width. A leaf
;; cannot signal an error in place of the exact, sign-filled result.
(loop for count in '(10 64) for id from 1110
      for core = (test-core 0 3 `((1 :constant 0 -1025) (2 :constant 1 ,count)
                                  (3 :ash-right 2 0 1) (4 :return 2)))
      for machine = (build-assigned-machine core id 1) do
        (assert (eq (if (= count 10) :leaf :template)
                    (machine-op-opcode (live-site machine 3))))
        (save-assigned (format nil "SHIFT-KNOWN-~D" count) machine))

;; The first result dies at the second shift. Exercise a low register
;; that also carries the helper's count, and an extended register.
(loop for reg in '(2 8) for id from 1112
      for core = (test-core 1 4 '((1 :constant 1 10) (2 :ash-right 2 0 1)
                                  (3 :ash-right 3 2 1) (4 :return 3)))
      do (save-assigned (format nil "SHIFT-TIED-~D" reg)
                        (build-assigned-machine core id 1 :bank (list reg))))

(let ((core (progv-core)))
  (egcl.abi::save-test "PROGV-T1" 393 1 2 4 (core-function-operations core))
  (save-assigned "PROGV-T2" (build-assigned-machine core 393 1)))

(let ((core (character-core)))
  (egcl.abi::save-test "CHARACTER-T1" 391 1 2 4 (core-function-operations core))
  (save-assigned "CHARACTER-T2" (build-assigned-machine core 391 1)))

(let ((*split-arithmetic* nil))
  (save-assigned "GENERIC-HOMES" (build-assigned-machine (generic-sum-core) 923 1 :bank '(2 3 6 7 8))))

(loop for bank in '(nil (2) (2 3 6 7 8)) for i from 0
      for machine = (build-assigned-machine (generic-sum-core) 923 1 :bank bank)
      for schedule = (schedule-assignment machine) do
        (dolist (site '(1 2))
          (assert (eq :generic-arithmetic (machine-op-opcode (live-site machine site))))
          (when (= i 2)
            (assert (gethash site (move-schedule-numeric-saves schedule)))))
        (save-assigned (format nil "GENERIC-~D" i) machine))

;; Return one cold argument at a time to inspect the register shuffle.
(let ((core (test-core 3 4 '((1 :logand 3 0 1 0) (2 :logand 3 3 2 0) (3 :return 3 0 1)))))
  (let ((*split-arithmetic* nil))
    (save-assigned "BIT-AND-HOMES" (build-assigned-machine core 977 1 :bank '(2 3 6 7 8))))
  (loop for bank in '(nil (2) (2 3 6 7 8)) for i from 0
        for machine = (build-assigned-machine core (+ 974 i) 1 :bank bank) do
          (dolist (site '(1 2))
            (assert (eq :generic-arithmetic (machine-op-opcode (live-site machine site)))))
          (save-assigned (format nil "BIT-AND-~D" i) machine)))
(egcl.abi::save-test "NUMERIC-LEFT" 952 1 2 2 '((1 :return 0)))
(egcl.abi::save-test "NUMERIC-RIGHT" 953 1 2 2 '((1 :return 1)))
(let ((core (test-core 3 4 '((1 :add 3 0 1 0) (2 :sub 3 3 2 0) (3 :return 3 0 1)))))
  (save-assigned "GENERIC-LINKED" (build-assigned-machine core 954 1 :bank '(2 3 6 7 8))))

(let ((core (rational-core)))
  (egcl.abi::save-test "RATIONAL-T1" 389 1 2 5 (core-function-operations core))
  (save-assigned "RATIONAL-T2" (build-assigned-machine core 389 1)))

(let ((core (complex-core)))
  (egcl.abi::save-test "COMPLEX-T1" 387 1 2 6 (core-function-operations core))
  (save-assigned "COMPLEX-T2" (build-assigned-machine core 387 1)))
(let ((core (double-cast-core)))
  (egcl.abi::save-test "F64-CAST-T1" 385 1 2 6 (core-function-operations core))
  (save-assigned "F64-CAST-T2" (build-assigned-machine core 385 1)))
(let ((core (single-cast-core)))
  (egcl.abi::save-test "F32-CAST-T1" 383 1 2 5 (core-function-operations core))
  (save-assigned "F32-CAST-T2" (build-assigned-machine core 383 1)))
(save-assigned "F32-ASSIGNED" (build-assigned-machine (single-core) 43 1))
(let ((core (single-exit-core)))
  (egcl.abi::save-test "F32-EXIT-T1" 365 1 4 6 (core-function-operations core))
  (save-assigned "F32-EXIT-T2" (build-assigned-machine core 365 1 :guard-fixnums t)))

(egcl.abi::save-test "F32-PRESSURE-T1" 366 1 4 8 (core-function-operations (single-pressure-core)))
(dolist (target '(:x64 :arm64))
  (dotimes (n 3)
    (let* ((m (single-pressure-machine target n))
           (plan (machine-function-assignment m))
           (bank (assignment-single-bank plan))
           (hi (first bank)))
      (flet ((choice (id) (gethash id (assignment-singles plan))))
        (assert (equal (single-placement-inputs (choice 3))
                       (make-list 2 :initial-element (or (car (last bank)) 0))))
        ;; With one register the nearer second result evicts the first.
        (assert (equal (single-placement-inputs (choice 4))
                       (list (if (= n 2) hi 0) (or (car (last bank)) 1))))
        (assert (= 3 (single-placement-loads (choice 7))))
        (when (eq target :x64) (save-assigned (format nil "F32-PRESSURE-~D" n) m))
        ;; An old physical copy is invalid after a poll or eviction.
        (when hi
          (let ((bad (choice (if (= n 1) 4 7))))
            (setf (first (single-placement-inputs bad)) hi
                  (single-placement-loads bad) (logand 2 (single-placement-loads bad))))
          (allocation-must-fail m plan)))))
  (let ((m (single-pressure-machine target 1)))
    (dolist (bad (list '(1) '(3 3) (list (single-register-count target))))
      (assert (handler-case (progn (assign-machine m :single-bank bad) nil)
                (error () t))))))

;; Even if the same SSA name reaches both uses, a call can destroy its
;; raw copy and a join can have multiple incoming register states.
(dolist (middle '(((2 :call 3 0 0))
                  ((2 :branch-nil 1 join) (3 :copy 3 1) (4 :label join))))
  (let* ((core (test-core 2 4 `((1 :single-add 2 0 1) ,@middle
                                (5 :single-mul 3 2 2) (6 :return 3))))
         (m (build-assigned-machine core 367 1))
         (table (assignment-singles (machine-function-assignment m))))
    (assert (null (single-placement-result (gethash 1 table))))
    (assert (= 1 (single-placement-loads (gethash 5 table))))))

(egcl.abi::save-test "SPILL-CHAIN-T1" 370 1 10 11 (core-function-operations (spill-chain-core)))
(save-assigned "SPILL-CHAIN-T2" (spill-chain-machine :x64))
(egcl.abi::save-test "PREFIX-T1" 372 1 3 5 (core-function-operations (prefix-core)))
(save-assigned "PREFIX-T2" (prefix-machine :x64))

(dolist (target '(:x64 :arm64))
  (let* ((m (single-reuse-machine target 4))
         (plan (machine-function-assignment m))
         (table (assignment-singles plan))
         (first (gethash 1 table))
         (second (gethash 2 table)))
    (assert (equal (single-placement-inputs second) (reverse (single-placement-inputs first))))
    (assert (every (lambda (r) (member r (assignment-single-bank plan)))
                   (single-placement-inputs first)))
    (assert (equal '(3 0 0 0 3)
                   (loop for id in '(1 2 3 4 6) collect (single-placement-loads (gethash id table)))))
    (setf (single-placement-loads first) 1)
    (allocation-must-fail m plan)
    (setf (single-placement-loads first) 3
          (second (single-placement-inputs first)) (first (single-placement-inputs first)))
    (allocation-must-fail m plan)))

(egcl.abi::save-test "F32-REUSE-T1" 374 1 2 6 (core-function-operations (single-reuse-core)))
(dotimes (n 5)
  (save-assigned (format nil "F32-REUSE-~D" n) (single-reuse-machine :x64 n)))

;; Trip counts belong to the original caller. Every cloned guard must
;; recover its own operands, even for a miss in the inlined child.
(let* ((root (test-core 3 6 '((1 :constant 3 0) (2 :constant 4 1)
                              (3 :label head) (4 :poll) (5 :exit-ge 3 0 done)
                              (6 :aref 5 1 3) (7 :call 2 0 2 5) (8 :add 3 3 4)
                              (9 :jump head) (10 :label done) (11 :return 2 3 1))))
       (leaf (test-core 2 2 '((1 :add 0 0 1) (2 :return 0))))
       (cfg (build-pruned-ssa root 471 1)))
  (labels ((resolve (def rev)
             (when (= rev 1) (case def (471 root) (472 leaf))))
           (job (bin &optional layout)
             (let* ((batch `(:egcl-profile 1
                             (471 1 5 ,egcl.abi::+profile-branch+ 4096 0 (1 4090) (2 6))
                             (471 1 5 ,egcl.abi::+profile-trips+ 6 0 (,bin 6))
                             ,@(when layout
                                 `((471 1 6 ,egcl.abi::+profile-layout+ 4090 0
                                    (,(1+ egcl.abi::+simple-vector-layout+) 500))))
                             (471 1 7 ,egcl.abi::+profile-call+ 4090 0 (,(1+ (ash 472 32)) 500))
                             (472 1 1 ,egcl.abi::+profile-tags+ 4090 0 (1 500))))
                    (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch) #'resolve)))
               (profiled-inline-job cfg snapshot #'resolve))))
    (let* ((short (job 1)) (generic (job 4)) (long (job 4 t)) (machine (inline-job-machine long))
           (ops (core-function-operations (cfg-core (machine-function-cfg machine)))))
      (assert (null (cfg-origins (machine-function-cfg (inline-job-machine short)))))
      ;; Keep the first check and the scalar entry. A generic AREF
      ;; may call out, so the unprofiled vector path keeps all four.
      (assert (= 2 (length (redundant-binding-guards machine))))
      (assert (null (redundant-binding-guards (inline-job-machine generic))))
      (assert (null (redundant-binding-guards (inline-job-machine short))))
      (assert (= 4 (count :inline-guard ops :key #'second)))
      (assert (= 4 (count :guard-add (selected-guards machine) :key #'second)))
      (assert (= 1 (count :poll ops :key #'second)))
      (egcl.abi::save-test "GROUP-CALLER" 471 1 3 6 (core-function-operations root))
      (egcl.abi::save-test "GROUP-LEAF" 472 1 2 2 (core-function-operations leaf))
      (egcl.abi::save-test "GROUP-NEW" 473 1 2 2 '((1 :sub 0 0 1) (2 :return 0)))
      (save-body (pathname (second sb-ext:*posix-argv*)) "GROUP-INLINE" (emit-inline-job generic))
      (save-body (pathname (second sb-ext:*posix-argv*)) "GROUP-VECTOR" (emit-inline-job long)))))

;; Matched consumers for the ignored multiple-value throughput probe.
(egcl.abi::save-test "MV-STEP" 408 1 1 2
                     '((1 :constant 1 1) (2 :add 1 0 1) (3 :return 1 0 1)))
(loop for name in '("FAST" "PACKET") for id from 409
      for ops = `((1 :constant 1 0) (2 :constant 2 0) (3 :constant 3 0)
                  (4 :label head) (5 :exit-ge 1 0 done)
                  (6 :save-call nil 0 1)
                  ,@(when (= id 410) '((7 :label boundary)))
                  (8 :bind-values 1 2 3) (9 :jump head)
                  (10 :label done) (11 :return 1 2 3))
      do (egcl.abi::save-test (format nil "MV-T1-~A" name) id 1 1 4 ops)
         (save-assigned (format nil "MV-T2-~A" name)
                        (build-assigned-machine (test-core 1 4 ops) id 1)))

;; A generic operation can overwrite a dying input. Returning the
;; original operand as a second value must prevent that reuse.
(dolist (keep '(nil t))
  (let* ((*prefer-ties* t)
         (core (test-core 3 5 `((1 :sub 3 0 1 0) (2 :add 4 3 2 0)
                                (3 :return 4 ,@(when keep '(0))))))
         (machine (build-assigned-machine core 955 1 :target :x64))
         (plan (machine-function-assignment machine))
         (input (first (allocated-inputs machine plan 1)))
         (difference (first (allocated-inputs machine plan 2)))
         (sum (first (allocated-inputs machine plan 3))))
    (assert (eq :generic-arithmetic (machine-op-opcode (live-site machine 1))))
    (assert (eq keep (not (equal input difference))))
    (assert (equal difference sum))
    (loop for n from 0 to 3 do
      (assign-machine machine :bank (subseq (register-bank :x64) 0 n)))))

;; The helper can rejoin with a non-fixnum. Only the literal is known
;; on either side of (- 7 x) followed by (+ result 7).
(let* ((core (test-core 1 3 '((1 :constant 1 7) (2 :sub 2 1 0 0)
                              (3 :add 2 2 1 0) (4 :return 2))))
       (machine (build-assigned-machine core 955 1 :bank '(2 3 6 7 8))))
  (assert (= 1 (machine-op-fixnum-mask (live-site machine 2))))
  (assert (= 2 (machine-op-fixnum-mask (live-site machine 3))))
  (save-assigned "GENERIC-SEVEN" machine)
  ;; A rejoining helper cannot justify skipping the next test.
  (setf (machine-op-fixnum-mask (live-site machine 3)) 3)
  (assert (nth-value 1 (ignore-errors (verify-fixnum-guards machine)))))

(let* ((core (test-core 3 5 '((1 :label head) (2 :poll) (3 :exit-ge 0 1 done)
                              (4 :constant 3 7) (5 :sub 2 3 2 0)
                              (6 :constant 4 1) (7 :add 0 0 4 0)
                              (8 :jump head) (9 :label done) (10 :return 2))))
       (m (build-assigned-machine core 956 1 :bank '(2 3 6 7 8))))
  (save-assigned "SEVEN-PROVED" m)
  (dolist (id '(5 7)) (setf (machine-op-fixnum-mask (live-site m id)) 0))
  (save-assigned "SEVEN-CHECKED" m))

;; The last signed byte displacement is -128. The adjacent slot must
;; keep all four displacement bytes instead of wrapping to +120.
(flet ((return-slot (slot)
         (egcl.abi::emit-baseline 1 1 17 17 (list (list 1 :return slot)))))
  (assert (search #(#x48 #x8b #x45 #x80 #xb9) (return-slot 15)))
  (assert (search #(#x48 #x8b #x85 #x78 #xff #xff #xff #xb9) (return-slot 16))))

;; A Before exit into RETURN must reconstruct RAX after forwarding.
;; A COPY can read a dead source, so it must not be replayed.
(egcl.abi::save-test "T1-LITERAL-RETURN" 960 1 1 2 '((1 :constant 1 42) (2 :return 1)))
(egcl.abi::save-test "T1-COPY-RETURN" 961 1 1 2 '((1 :copy 1 0) (2 :return 1)))

;; T1 stores use the same signed displacement boundary as loads.
(flet ((store-slot (slot)
         (egcl.abi::emit-baseline 1 1 17 17
                                  (list (list 1 :copy slot 0) (list 2 :return slot)))))
  (assert (search #(#x48 #x8b #x45 #xf8 #x48 #x89 #x45 #x80) (store-slot 15)))
  (assert (search #(#x48 #x8b #x45 #xf8 #x48 #x89 #x85 #x78 #xff #xff #xff) (store-slot 16))))

;; Without split arithmetic, assigned arithmetic uses the template for
;; unguarded operands. Check both sides of the disp8 boundary in the same body.
(let* ((core (test-core 1 17 '((1 :rational-product 15 0 0)
                               (2 :rational-product 16 15 0) (3 :return 16))))
       (code (let ((*split-arithmetic* nil))
               (emit-assigned-x64 (build-assigned-machine core 1 1)))))
  (assert (search #(#x48 #x89 #x7d #xf8) code)) ; incoming RDI
  (assert (search #(#x48 #x89 #x45 #x80) code))
  (assert (search #(#x48 #x8b #x45 #x80) code))
  (assert (search #(#x48 #x89 #x85 #x78 #xff #xff #xff) code))
  (assert (search #(#x48 #x8b #x85 #x78 #xff #xff #xff) code)))

;; A symbol relocation through RAX requires a wide store even in a
;; nearby slot. Exercise both a register-starved leaf and the exact
;; argument count shortcut for a function with &REST.
(let* ((core (test-core 0 1 '((1 :symbol 0 5) (2 :return 0))))
       (code (emit-assigned-x64 (build-assigned-machine core 1 1 :bank nil)))
       (c (egcl.abi::make-body-code))
       (publish #(#x48 #x8b #x05 0 0 0 0 #x48 #x89 #x85)))
  (assert (search publish code))
  (egcl.abi::emit-ranged-entry c 0 1 3 #(7)
                               (lambda (slot reg) (egcl.abi::emit-home-operand c #x89 reg slot 3))
                               'failure t 'transfer nil nil '(done (2 :symbol 5)))
  (assert (search publish (egcl.abi::body-code-bytes c) :end2 (egcl.abi::pc c))))

;; A numeric comparison can keep assigned registers only with two
;; independent fixnum witnesses. Unknown inputs still need the helper.
(dolist (source '((:array-size 1 0) (:copy 1 0)))
  (let* ((core (test-core 1 3 `((1 ,@source) (2 :constant 2 128)
                                (3 :branch-real-ge 1 2 large) (4 :return 1)
                                (5 :label large) (6 :return 2))))
         (machine (build-assigned-machine core 939 1 :target :x64))
         (op (live-site machine 3))
         (known (eq (first source) :array-size)))
    (assert (= (machine-op-fixnum-mask op) (if known 3 0)))
    (assert (eq known (equal (machine-op-clobbers op) '(:flags))))))

;; Entry guards prove the original argument only. A computed replacement
;; or an untyped seed cannot inherit it from the reused frame slot.
(let ((egcl.abi::*machine-target* :x64))
  (dolist (seed '(0 2))
    (let* ((core (test-core 3 6
                   `((1 :copy 3 ,seed) (2 :label head) (3 :poll)
                     (4 :branch-real-ge 3 1 done)
                     (5 :constant 4 1) (6 :add 5 2 4)
                     (7 :add 3 3 4) (8 :jump head) (9 :label done) (10 :return 3))))
           (typed (zerop seed)))
      (setf (core-function-types core) '((0 . fixnum) (1 . fixnum)))
      (let* ((m (build-helper-machine core nil))
             (test (live-site m 4))
             (step (live-site m 7)))
        (assert (eq :generic-arithmetic (machine-op-opcode (live-site m 6))))
        (assert (eq (if typed :guard-add :generic-arithmetic) (machine-op-opcode step)))
        (assert (= (if typed 3 0) (machine-op-fixnum-mask test)))
        (when typed
          (assert (= 3 (machine-op-fixnum-mask step)))
          (assert (not (machine-op-no-overflow step)))
          (setf (machine-function-entry-checks m) nil)
          (allocation-must-fail m (machine-function-assignment m)))))))

;; Both operands may vary. Check a nonliteral stride, a loop-carried
;; accumulator, and baseline recovery when either guard fails.
(let* ((egcl.abi::*machine-target* :x64)
       (ops '((1 :constant 3 0) (2 :constant 4 1) (3 :label head) (4 :poll)
              (5 :branch-real-ge 3 0 done) (6 :add 1 1 2) (7 :sub 0 0 4)
              (8 :jump head) (9 :label done) (10 :return 1)))
       (core (test-core 3 5 ops)))
  (setf (core-function-types core) '((0 . fixnum) (1 . fixnum) (2 . fixnum)))
  (let ((m (build-helper-machine core nil)))
    (assert (eq :guard-add (machine-op-opcode (live-site m 6))))
    (assert (eq :guard-sub (machine-op-opcode (live-site m 7))))
    (assert (= 3 (machine-op-fixnum-mask (live-site m 6))))
    (egcl.abi::save-test "DECLARED-BASE" 1 1 3 5 ops)
    (save-assigned "DECLARED-HOT" m)))

(let ((egcl.abi::*machine-target* :x64))
  ;; A copy of the original argument inherits the entry layout, but a
  ;; loop-carried replacement in the same slot must be checked locally.
  (dolist (replace '(nil t))
    (let* ((ops `((1 :constant 3 0) (2 :constant 4 1) (3 :label head) (4 :poll)
                  (5 :branch-real-ge 3 1 done) (6 :copy 5 0) (7 :store 6 5 3 2)
                  ,@(when replace '((8 :copy 0 2)))
                  (9 :add 3 3 4) (10 :jump head) (11 :label done) (12 :return 3)))
           (core (test-core 3 7 ops)))
      (setf (core-function-types core) '((1 . fixnum)))
      (let* ((m (build-helper-machine core #(7 400 400 0 0 0)))
             (store (live-site m 7)))
        (assert (eq :guard-octet-store (machine-op-opcode store)))
        (assert (null (machine-op-outputs store)))
        (assert (eq (not replace) (entry-vector-layout-p m store :octets)))
        (unless replace
          (assert (equal '((0 :octets 0 7) (1)) (machine-function-entry-checks m)))
          (egcl.abi::save-test "BYTE-LOOP" 1 1 3 7 ops)
          (save-assigned "BYTE-LOOP-T2" m))))))

(let ((egcl.abi::*machine-target* :x64))
  ;; A local vector can change at a backedge. The entry check covers
  ;; only an invariant owner and a proven nonnegative induction.
  (dolist (variant '(nil :copy :replace :negative :jump :wide :unknown))
    (let* ((ops `(,@(if (eq variant :copy)
                         ;; Only the copy survives the reuse of home 2.
                         '((1 :car 2 0) (18 :copy 1 2))
                         '((1 :car 1 0)))
                  ,(case variant (:unknown '(2 :car 2 0))
                                              (:negative '(2 :constant 2 -1))
                                              (otherwise '(2 :constant 2 0)))
                  (3 :constant 3 0)
                  ,@(when (eq variant :jump) '((4 :jump head)))
                  (5 :label head) (6 :poll) (17 :copy 5 2)
                  (7 :constant 4 ,(if (eq variant :wide) #x40000000 4))
                  (8 :branch-real-ge 5 4 done) (9 :aref 5 1 2) (10 :add 3 3 5)
                  ,@(when (eq variant :replace) '((11 :car 1 0)))
                  (12 :constant 4 1) (13 :add 2 2 4) (14 :jump head)
                  (15 :label done) (16 :return 3)))
           (m (build-helper-machine (test-core 1 6 ops)
                                    #(9 0 400 400 0 0 10 400 400 0 0 0 13 400 400 0 0 0)))
           (site (x64-loop-vector-guard m (schedule-assignment m)
                                        (first (machine-function-regions m)) ops)))
      (assert (if (member variant '(nil :copy)) (eql 4 (fifth site)) (null site)))
      (when (eq variant :copy)
        (assert (equal (fourth site) (second (assoc 1 (frame-recipe-sources (third site)))))))
      (let ((test (gethash 8 (move-schedule-comparisons (schedule-assignment m)))))
        (case variant
          ((nil)
           (assert (equal (assigned-comparison-right test) '(:immediate 4 7)))
           (assert (eq :dead (machine-op-opcode (live-site m 17)))))
          ((:wide :unknown)
           ;; A sign-extended imm32 cannot hold the tagged wide bound.
           ;; A returning real helper still needs both operands.
           (assert (not (and test (eq (first (assigned-comparison-right test)) :immediate)))))))
      (unless variant
        (egcl.abi::save-test "LOCAL-VECTOR" 1 1 1 6 ops)
        (with-open-file (out (merge-pathnames "LOCAL-VECTOR-T2" (pathname (second sb-ext:*posix-argv*)))
                             :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
          (write-sequence (emit-assigned-x64 m :helper-backoff t) out))))))

(let ((egcl.abi::*machine-target* :x64))
  ;; Two computed indices share a single check of the local table.
  ;; Only the access with the larger upper bound needs element 3.
  (dolist (other '(nil t))
    (let* ((ops `((1 :car 1 0) (2 :constant 2 0) (3 :constant 3 0)
                  (4 :constant 4 4) (5 :label head) (6 :poll) (7 :exit-ge 2 4 done)
                  (8 :constant 5 1) (9 :logand 6 2 5) (10 :add 7 6 6)
                  (11 :add 8 7 5) (12 :aref 9 1 7)
                  ,@(when other '((13 :cdr 1 0)))
                  (14 :aref 10 1 8) (15 :add 3 3 9) (16 :add 3 3 10)
                  (17 :add 2 2 5) (18 :jump head) (19 :label done) (20 :return 3)))
           (m (build-helper-machine (test-core 1 11 ops)
                                    #(12 0 400 400 0 0 14 0 400 400 0 0)))
           (guard (x64-loop-vector-guard m (schedule-assignment m)
                                         (first (machine-function-regions m)) ops)))
      (if other
          (assert (null guard))
          (progn
            (assert (eql (fifth guard) 4))
            (assert (equal (second guard) (list (live-site m 14) (live-site m 12))))
            (egcl.abi::save-test "TABLE-READS" 1 1 1 11 ops)
            (with-open-file (out (merge-pathnames "TABLE-READS-T2" (pathname (second sb-ext:*posix-argv*)))
                                 :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
              (write-sequence (emit-assigned-x64 m :helper-backoff t) out)))))))

(let ((egcl.abi::*machine-target* :x64))
  ;; Changing the representation of the subscript is legal only until
  ;; the last consuming load. A poll, local guard or later use needs
  ;; the real product in its assigned location.
  (dolist (variant '(nil :four :eight :live :poll :local :large :nonpower :layout))
    (let* ((ops `((1 :car 1 0) (2 :constant 2 0) (3 :constant 3 0)
                  (4 :constant 4 4) (5 :label head) (6 :poll) (7 :exit-ge 2 4 done)
                  (8 :constant 5 1) (9 :logand 6 2 5)
                  (10 :constant 11 ,(case variant (:nonpower 3) (:four 4) (:eight 8) (t 2)))
                  (11 :integer-product 7 6 11) (12 :copy 8 7)
                  (13 :constant 11 ,(if (eq variant :large) 64 1)) (14 :add 8 8 11)
                  ,@(when (eq variant :poll) '((15 :poll)))
                  (16 :aref 9 1 7) (17 :aref 10 1 8)
                  (18 :add 3 3 9) (19 :add 3 3 10)
                  ,@(when (eq variant :live) '((20 :add 3 3 8)))
                  (21 :add 2 2 5) (22 :jump head) (23 :label done) (24 :return 3)))
           (m (build-helper-machine (test-core 1 12 ops)
                                    (if (eq variant :layout) #(16 0 400 400 0 0 17 0 400 400 0 0)
                                        #(16 0 400 0 400 0 17 0 400 0 400 0))))
           (s (schedule-assignment m))
           (guard (x64-loop-vector-guard m s (first (machine-function-regions m)) ops))
           (reads (if (eq variant :local) (last (second guard)) (second guard)))
           (plan (x64-scaled-word-reads m nil reads ops))
           (shift (case variant ((nil) 1) (:four 2) (:eight 3))))
      (when (eq variant :layout)
        (assert (= (length reads) 2))
        (assert (eql (machine-op-immediate (first reads)) egcl.abi::+simple-vector-layout+)))
      (if (null shift)
          (assert (zerop (hash-table-count plan)))
          (progn
            (assert (eq :copy (gethash 11 plan)))
            (assert (eq :copy (gethash 14 plan)))
            (assert (equal (cons shift 0) (gethash 16 plan)))
            (assert (equal (cons shift 2) (gethash 17 plan)))
            (emit-assigned-x64 m :helper-backoff t))))))

(let ((egcl.abi::*machine-target* :x64))
  ;; A slice can discharge a test on the updated index, but not a
  ;; tighter lower bound or a similar test on a different SSA value.
  (dolist (variant '(nil :low :other))
    (let* ((ops `((1 :symbol 7 0) (2 :fixnum-test 8 1 7 0 63) (3 :branch-nil 8 miss)
                  (4 :constant 3 0) (5 :constant 4 0)
                  (6 :label head) (7 :poll) (8 :exit-ge 3 2 done)
                  (9 :aref 5 0 1) (10 :add 4 4 5)
                  (11 :constant 6 1) (12 :add 3 3 6) (13 :add 1 1 6)
                  (14 :symbol 7 0)
                  (15 :fixnum-test 8 ,(if (eq variant :other) 5 1) 7 ,(if (eq variant :low) 2 0) 63)
                  (16 :branch-nil 8 miss) (17 :jump head)
                  (18 :label done) (19 :return 4)
                  (20 :label miss) (21 :constant 4 -1) (22 :return 4)))
           (m (build-helper-machine (test-core 3 9 ops)
                                    #(9 400 400 0 0 0 10 400 400 0 0 0 12 400 400 0 0 0 13 400 400 0 0 0)))
           (s (schedule-assignment m))
           (predicates (x64-predicate-branches (machine-function-cfg m) s))
           (original (gethash 16 predicates))
           (guard (x64-loop-vector-guard m s (first (machine-function-regions m)) ops predicates)))
      (assert (sixth guard))
      (assert (consp original))
      (assert (eql (fifth (sixth guard)) (unless variant 63)))
      (assert (eq (gethash 16 predicates) (if variant original :omit)))))

  ;; The counter bounds a different, lockstep subscript. Changing
  ;; either stride, the initial counter or the owner invalidates it.
  (dolist (variant '(nil :counter :index :seed :owner :late))
    (let* ((ops `((1 :constant 3 ,(if (eq variant :seed) -1 0)) (2 :constant 4 0)
                  (3 :label head) (4 :poll)
                  ,@(unless (eq variant :late) '((5 :exit-ge 3 2 done)))
                  (6 :aref 5 0 1) (7 :add 4 4 5)
                  ,@(when (eq variant :late) '((5 :exit-ge 3 2 done)))
                  ,@(when (eq variant :owner) '((8 :copy 0 5)))
                  (9 :constant 6 ,(if (eq variant :counter) 2 1)) (10 :add 3 3 6)
                  (11 :constant 6 ,(if (eq variant :index) 2 1)) (12 :add 1 1 6)
                  (13 :jump head) (14 :label done) (15 :return 4)))
           (m (build-helper-machine (test-core 3 7 ops)
                                    #(6 400 400 0 0 0 7 400 400 0 0 0 10 400 400 0 0 0 12 400 400 0 0 0)))
           (guard (x64-loop-vector-guard m (schedule-assignment m)
                                         (first (machine-function-regions m)) ops)))
      (if variant
          (assert (null guard))
          (progn
            ;; Under pressure the bound survives in its home across
            ;; both the fast poll and the collecting path.
            (let ((*prefer-ties* t))
              (attach-assignment m '(2 3 6 7 8)))
            (let ((test (gethash 5 (move-schedule-comparisons (schedule-assignment m)))))
              (assert (equal (assigned-comparison-right test) '(:slot 2)))
              (assert (= (assigned-comparison-fixnum-mask test) 3)))
            (assert guard)
            (assert (eq (first (sixth guard)) (live-site m 6)))
            (egcl.abi::save-test "BYTE-SLICE" 1 1 3 7 ops)
            (with-open-file (out (merge-pathnames "BYTE-SLICE-T2" (pathname (second sb-ext:*posix-argv*)))
                                 :element-type '(unsigned-byte 8) :direction :output :if-exists :supersede)
              (write-sequence (emit-assigned-x64 m :helper-backoff t) out)))))))

(let ((egcl.abi::*machine-target* :x64))
  (dolist (extra '(nil (16 :copy 1 0) (16 :store 10 1 3 9) (16 :copy 5 1)))
    (let* ((ops `((1 :add 6 2 4) (2 :add 7 3 4) (3 :label head) (4 :poll)
                  (5 :branch-real-ge 3 7 done) (6 :branch-nil 5 advance)
                  (7 :jump check) (8 :label advance) (9 :constant 8 1)
                  (10 :add 2 2 8) (11 :label check) (12 :branch-real-ge 2 6 done)
                  (13 :aref 9 0 2) (14 :store 10 1 3 9) (15 :nil 5)
                  ,@(when extra (list extra))
                  (17 :constant 8 1) (18 :add 3 3 8) (19 :jump head)
                  (20 :label done) (21 :return 3 2 5)))
           (m (build-helper-machine (test-core 6 11 ops)
                  #(1 400 400 0 0 0 2 400 400 0 0 0 10 400 400 0 0 0
                    13 400 400 0 0 0 14 400 400 0 0 0 18 400 400 0 0 0)))
           (region (first (machine-function-regions m)))
           (copy (x64-copy-loop m (schedule-assignment m) region)))
      (assert (eq (not extra) (not (null copy))))
      (unless extra
        (egcl.abi::save-test "BYTE-COPY" 1 1 6 11 ops)
        (save-assigned "BYTE-COPY-T2" m)))))

;; Only a complete, effect-free path back to the header may commit a
;; scan iteration. In particular, a failed proof after a write must
;; discard the entire proposed iteration.
(flet ((trace-trip (extra &optional (step 1))
         (scan-interior
          `((1 :label head) (2 :poll) (3 :branch-real-ge 2 4 done)
            (4 :aref 5 0 2) (5 :store 6 1 3 5)
            ,@(when extra (list extra))
            (7 :constant 6 ,step) (8 :add 2 2 6) (9 :add 3 3 6)
            (10 :jump head) (11 :label done) (12 :return 3))
          'head '(0 1 2 3 4) 7)))
  (assert (equal (first (trace-trip nil))
                 '(:advance 1 1 ((0 (:number 0 255 (:byte 0)))))))
  (dolist (step '(-1 0 9)) (assert (null (trace-trip nil step))))
  (dolist (extra '((6 :poll) (6 :aref 5 0 2) (6 :copy 4 2) (6 :call 5 0 5)
                   (6 :copy 1 5) (6 :store 6 1 3 3) (6 :store 6 1 3 6)))
    (assert (null (trace-trip extra)))))

;; A returned character must retain its tag, even when CHAR-CODE also
;; consumes it. Exercise both general and simple reads.
(dolist (op '(:char :schar))
  (dolist (keep '(nil t))
    (let* ((core (test-core 2 4 `((1 ,op 2 0 1) (2 :char-code 3 2)
                                 (3 :return 3 ,@(when keep '(2))))))
           (m (build-assigned-machine core 1857 1 :target :x64))
           (pairs (x64-character-codes (machine-function-cfg m) (schedule-assignment m))))
      (if keep
          (assert (null pairs))
          (assert (and (gethash 1 pairs) (gethash 2 pairs))))
      (when (eq op :schar)
        (save-assigned (if keep "SCALAR-BOTH" "SCALAR-READ") m)))))

;; CODE-CHAR and the adjacent write each have their own error edge.
;; Only an unobserved character and store result permit a direct write.
(dolist (result '(5 3 4))
  (let* ((core (test-core 3 6 `((1 :code-char 3 2) (2 :schar-store 4 0 1 3)
                                (3 :schar 5 0 1) (4 :return ,result))))
         (m (build-assigned-machine core 1179 1 :target :x64))
         (pairs (x64-scalar-stores m (schedule-assignment m))))
    (if (= result 5)
        (progn
          (assert (gethash 1 pairs))
          (save-assigned "SCALAR-STORE" m))
        (assert (null pairs)))))

;; Two paths share one output operation. The mask proves a Unicode
;; scalar only on the first path. The second must still check its input.
(let* ((core (test-core 4 8
               '((1 :branch-nil 3 raw) (2 :constant 4 255) (3 :logand 5 2 4)
                 (4 :jump join) (5 :label raw) (6 :copy 5 2) (7 :jump join)
                 (8 :label join) (9 :code-char 6 5) (10 :schar-store 7 0 1 6)
                 (11 :schar 7 0 1) (12 :return 7))))
       (m (build-assigned-machine core 1180 1 :target :x64 :bank nil))
       (schedule (schedule-assignment m))
       (pairs (x64-scalar-stores m schedule))
       (entry (fifth (gethash 9 pairs))))
  (assert entry)
  (assert (eq entry (gethash 4 (move-schedule-targets schedule))))
  (assert (not (eq entry (gethash 7 (move-schedule-targets schedule)))))
  (save-assigned "SCALAR-JOIN" m))

;; Either operand may bound the result. A nonnegative mask proves
;; the comparison safe even when the other operand was a bignum.
(dolist (mask '(-1 0 255))
  (dolist (args '((0 1) (1 0)))
    (let* ((core (test-core 1 4 `((1 :constant 1 ,mask) (2 :logand 2 ,@args)
                                  (3 :constant 3 128) (4 :branch-real-ge 2 3 done)
                                  (5 :return 2) (6 :label done) (7 :return 0))))
           (m (build-assigned-machine core 939 1 :target :x64)))
      (assert (eql mask (machine-op-immediate (live-site m 2))))
      (assert (= (if (minusp mask) 0 3) (machine-op-fixnum-mask (live-site m 4)))))))
