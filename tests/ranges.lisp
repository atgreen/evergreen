;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun range-site (cfg id)
  (find id (bb-instructions (at-site cfg id)) :key #'instruction-id))

(assert (equal (checked-product-range (fix-range 0) 2) (cons 0 (1- +fix-high+))))
(assert (equal (checked-product-range (fix-range +fix-low+ -1) 2) (cons +fix-low+ -2)))
(assert (equal (checked-product-range (fix-range) 3)
               (cons (* 3 (ceiling +fix-low+ 3)) (* 3 (floor +fix-high+ 3)))))
(assert (equal (checked-product-range (fix-range +fix-high+) 2) (fix-range)))
(assert (equal (checked-product-range nil -1) (cons (- +fix-high+) +fix-high+)))
(assert (equal (checked-product-range nil 0) '(0 . 0)))
(assert (equal (checked-product-range (fix-range 1) -2) (cons +fix-low+ -2)))

;; A safe probe returns a tagged integer, including when the result
;; is zero. Wider counts still need the NIL arm and the exact helper.
(dolist (count '(0 54 55 63 -1 -62 -63))
  (multiple-value-bind (cfg loops analysis)
      (build-analyzed-ssa
       (test-core 1 6
         `((1 :constant 1 255) (2 :logand 2 0 1) (3 :constant 3 ,count)
           (4 :try-ash 4 2 3) (5 :copy 5 4) (6 :branch-nil 5 fallback)
           (7 :jump done) (8 :label fallback) (9 :copy 5 0)
           (10 :label done) (11 :return 5))) 11 1)
    (declare (ignore loops))
    (let ((result (first (gethash (range-site cfg 11) (range-analysis-inputs analysis)))))
      (assert (equal result (and (<= -62 count 54) (cons 0 (ash 255 count))))))))

(flet ((probe (value counts)
         (instruction-range (make-instruction :op :try-ash) (list value counts) nil)))
  (assert (equal (probe '(-21 . 17) '(-32 . 7)) '(-2688 . 2176)))
  (assert (equal (probe '(-21 . -5) '(-3 . 3)) '(-168 . -1)))
  (assert (equal (probe '(-1 . 0) '(-1 . 62)) (cons +fix-low+ 0)))
  (assert (null (probe '(-1 . 0) '(-2 . 62)))) ; count difference would wrap
  (assert (null (probe '(-2 . 0) '(-1 . 62))))
  (assert (null (probe '(0 . 1) '(-1 . 62)))))

(dolist (op '(:integer-product :rational-product))
  (flet ((scaled (value factor)
           (instruction-range (make-instruction :op op) (list value factor) nil)))
    (assert (equal (scaled '(0 . 4) '(-8 . -8)) '(-32 . 0)))
    (assert (equal (scaled '(-3 . 2) '(-5 . -5)) '(-10 . 15)))
    (assert (null (scaled (fix-range) '(-1 . -1))))
    (assert (null (scaled '(-2147483648 . 0) '(-2147483648 . -2147483648))))
    (assert (null (scaled nil '(-8 . -8))))))

(dolist (op '(:logior :logxor))
  (flet ((bits (a b)
           (instruction-range (make-instruction :op op) (list a b) nil)))
    ;; Exact bounds: 128 OR 80 is 208, and only LOGXOR can clear the 1.
    (assert (equal '(0 . 208) (bits '(0 . 80) '(0 . 128))))
    (assert (equal '(0 . 0) (bits '(0 . 0) '(0 . 0))))
    (assert (equal (fix-range (if (eq op :logior) 1 0) +fix-high+) (bits '(1 . 1) (fix-range 0 +fix-high+))))
    (assert (equal (fix-range +fix-low+ -1) (bits (fix-range +fix-low+ -1) '(0 . 255))))
    (assert (null (bits nil '(0 . 255))))))

;; The strict bound proves room for one increment on the successful
;; path. Importing a frame after the access loses the proof.
(dolist (access '((:svref 3 0 1) (:schar 3 0 1)
                  (:svstore 3 0 1 2) (:schar-store 3 0 1 2)
                  (:aref 3 0 1) (:char 3 0 1)
                  (:store 3 0 1 2) (:char-store 3 0 1 2)))
  (let* ((core (test-core 3 6
                 `((1 :copy 4 1) (2 ,@access) (3 :label next)
                   (4 :constant 3 1) (5 :add 5 4 3) (6 :return 5))))
         (cfg (build-loop-ssa core 1 1))
         (analysis (analyze-ranges cfg))
         (add (range-site cfg 5))
         (osr (analyze-ranges cfg :unknown-entries (list (at-site cfg 3)))))
    (assert (gethash add (range-analysis-safe analysis)))
    (assert (not (gethash add (range-analysis-safe osr))))))

(let* ((core (test-core 2 5
               '((1 :svref 2 0 1) (2 :constant 3 2) (3 :add 4 1 3) (4 :return 4))))
       (cfg (build-loop-ssa core 1 1)))
  ;; A tagged length alone does not prove room for a second step.
  (assert (not (gethash (range-site cfg 3) (range-analysis-safe (analyze-ranges cfg))))))

;; A bypass or an overwritten index must keep the checked addition.
(dolist (body '(((1 :branch-nil 2 skip) (2 :svref 3 0 1) (3 :label skip))
                ((1 :schar-store 3 0 1 2) (2 :copy 1 2))))
  (let* ((core (test-core 3 6
                 `(,@body (4 :constant 4 1) (5 :add 5 1 4) (6 :return 5))))
         (cfg (build-loop-ssa core 1 1)))
    (assert (not (gethash (range-site cfg 5) (range-analysis-safe (analyze-ranges cfg)))))))

;; A successful CHAR-CODE bounds the addend, even with an unknown
;; character argument. A synthetic arrival after the conversion must
;; forget both operands. Keep overflow possible near the fixnum limit.
(dolist (bias (list #xffffffff +fix-high+))
  (let* ((core (test-core 1 4
                 `((1 :char-code 1 0) (2 :constant 2 ,bias)
                   (3 :jump join) (4 :label join) (5 :add 3 1 2) (6 :return 3))))
         (cfg (build-analyzed-ssa core 1 1))
         (analysis (analyze-ranges cfg))
         (add (range-site cfg 5))
         (imported (analyze-ranges cfg :unknown-entries (list (at-site cfg 4)))))
    (assert (equal '(0 . #x10ffff) (first (gethash add (range-analysis-inputs analysis)))))
    (assert (eq (< bias +fix-high+) (gethash add (range-analysis-safe analysis))))
    (assert (not (gethash add (range-analysis-safe imported))))))

;; The shift count joins from two branches. Larger counts round negative
;; inputs up toward -1 and positive inputs down toward zero.
(loop for (low high a b expected) in
      '((-101 -5 1 3 (-51 . -1)) (5 101 1 3 (0 . 50))
        (-101 101 1 3 (-51 . 50)) (-101 101 0 62 (-101 . 101))
        (-101 101 -1 1 nil))
      for core = (test-core 2 6
                   `((1 :symbol 2 0) (2 :fixnum-test 3 0 2 ,low ,high)
                     (3 :branch-nil 3 miss) (4 :branch-nil 1 other)
                     (5 :constant 4 ,a) (6 :jump join)
                     (7 :label other) (8 :constant 4 ,b) (9 :label join)
                     (10 :ash-right 5 0 4) (11 :constant 4 1)
                     (12 :add 5 5 4) (13 :return 5)
                     (14 :label miss) (15 :return 0)))
      for cfg = (build-loop-ssa core 11 1)
      for add = (range-site cfg 12)
      for analysis = (analyze-ranges cfg)
      for imported = (analyze-ranges cfg :unknown-entries (list (at-site cfg 9))) do
        (assert (equal expected (first (gethash add (range-analysis-inputs analysis)))))
        (assert (eq (not (null expected)) (gethash add (range-analysis-safe analysis))))
        (assert (not (gethash add (range-analysis-safe imported)))))

;; Hashing adds one after truncating to 32 bits. EQL and the integer
;; helper share the opcode but have different result representations.
(dolist (args '((0 0) (1 0 1) (2 0 1)))
  (let* ((core (test-core 2 5 `((1 :key-call 2 ,@args) (2 :logand 3 2 1)
                                (3 :ash-right 4 3 1) (4 :return 4))))
         (cfg (build-loop-ssa core 11 1))
         (inputs (range-analysis-inputs (analyze-ranges cfg)))
         (hash (zerop (first args))))
    (assert (equal (when hash '(1 . #x100000000)) (first (gethash (range-site cfg 2) inputs))))
    (assert (equal (when hash '(0 . #x100000000)) (first (gethash (range-site cfg 3) inputs))))))

;; The same operand reaches both arms. Only the non-NIL successor
;; establishes its interval, and an OSR import can bypass that test.
(let* ((core (test-core 1 4 '((1 :symbol 1 0)
                              (2 :fixnum-test 2 0 1 0 100)
                              (3 :branch-nil 2 miss)
                              (4 :constant 3 1) (5 :add 0 0 3) (6 :return 0)
                              (7 :label miss) (8 :constant 3 1)
                              (9 :add 0 0 3) (10 :return 0))))
       (cfg (build-loop-ssa core 11 1))
       (analysis (analyze-ranges cfg))
       (hit (range-site cfg 5))
       (miss (range-site cfg 9))
       (imported (analyze-ranges cfg :unknown-entries (list (at-site cfg 4)))))
  (assert (equal '(0 . 100) (first (gethash hit (range-analysis-inputs analysis)))))
  (assert (gethash hit (range-analysis-safe analysis)))
  (assert (not (gethash miss (range-analysis-safe analysis))))
  (assert (not (gethash hit (range-analysis-safe imported)))))

;; FLET can bind the same value to a parameter and an outer variable.
;; A saved predicate can be copied independently of the tested value.
(dolist (rebind '(nil t))
  (let* ((core (test-core 2 8
                 `((1 :copy 2 0) (2 :copy 3 2) (3 :symbol 4 0)
                   (4 :fixnum-test 5 3 4 0 100) (5 :copy 6 5)
                   ,@(when rebind '((6 :copy 0 1)))
                   (7 :branch-nil 6 miss) (8 :constant 7 1)
                   (9 :add 0 0 7) (10 :add 2 2 7) (11 :return 0 2)
                   (12 :label miss) (13 :constant 7 1)
                   (14 :add 0 0 7) (15 :return 0))))
         (cfg (build-loop-ssa core 11 1))
         (safe (range-analysis-safe (analyze-ranges cfg)))
         (osr (analyze-ranges cfg :unknown-entries (list (at-site cfg 8)))))
    (assert (eq (not rebind) (gethash (range-site cfg 9) safe)))
    (assert (gethash (range-site cfg 10) safe))
    (assert (not (gethash (range-site cfg 14) safe)))
    (assert (not (gethash (range-site cfg 10) (range-analysis-safe osr))))))

;; An alternate entry can independently supply the predicate, the
;; parameter, or the original argument. A copy made before that entry
;; cannot prove the two imported values agree.
(dolist (split '(before-test before-branch))
  (let* ((core (test-core 1 5
                 `((1 :copy 1 0) (2 :symbol 2 0)
                   ,@(when (eq split 'before-test) '((3 :jump entry) (4 :label entry)))
                   (5 :fixnum-test 3 1 2 0 100)
                   ,@(when (eq split 'before-branch) '((6 :jump entry) (7 :label entry)))
                   (8 :branch-nil 3 miss) (9 :constant 4 1)
                   (10 :add 0 0 4) (11 :add 1 1 4) (12 :return 0 1)
                   (13 :label miss) (14 :return 0))))
         (cfg (build-loop-ssa core 11 1))
         (entry (at-site cfg (if (eq split 'before-test) 4 7)))
         (normal (range-analysis-safe (analyze-ranges cfg)))
         (safe (range-analysis-safe (analyze-ranges cfg :unknown-entries (list entry)))))
    (assert (gethash (range-site cfg 10) normal))
    (assert (gethash (range-site cfg 11) normal))
    (assert (not (gethash (range-site cfg 10) safe)))
    (assert (eq (eq split 'before-test) (gethash (range-site cfg 11) safe)))))

;; A predicate that dominates a diamond still describes the original
;; argument. A phi that can choose a different argument breaks the link.
(dolist (rebind '(nil t))
  (let* ((core (test-core 2 6
                 `((1 :symbol 2 0) (2 :fixnum-test 3 0 2 0 100)
                   (3 :copy 4 0) (4 :branch-nil 1 other) (5 :jump join)
                   (6 :label other) ,@(when rebind '((7 :copy 4 1)))
                   (8 :label join) (9 :branch-nil 3 miss)
                   (10 :constant 5 1) (11 :add 0 4 5) (12 :return 0)
                   (13 :label miss) (14 :return 0))))
         (cfg (build-loop-ssa core 11 1))
         (safe (range-analysis-safe (analyze-ranges cfg))))
    (assert (eq (not rebind) (gethash (range-site cfg 11) safe)))))

;; A returning fallback must rejoin without the proof. Checking a
;; different predicate or overwriting the input also invalidates it.
(dolist (body '(((3 :branch-nil 1 miss) (4 :jump join) (5 :label miss) (6 :return 1) (7 :label join))
                ((3 :branch-nil 3 miss) (4 :jump join) (5 :label miss) (6 :label join))
                ((3 :branch-nil 3 miss) (4 :copy 0 1) (5 :jump join) (6 :label miss)
                 (7 :return 1) (8 :label join))))
  (let* ((cfg (build-loop-ssa
               (test-core 2 5 `((1 :symbol 2 0) (2 :fixnum-test 3 0 2 0 100)
                                  ,@body (9 :constant 4 1)
                                  (10 :sub 0 0 4) (11 :return 0))) 11 1)))
    (assert (not (gethash (range-site cfg 10)
                          (range-analysis-safe (analyze-ranges cfg)))))))

;; Reject a singleton only at an interval endpoint. In particular
;; crossing an interior limit does not make an overshooting loop safe.
(dolist (case '((0 10 0 1 10) (0 10 10 0 9) (-1 10 0 -1 10)))
  (destructuring-bind (lo hi limit low high) case
    (dolist (operands '((0 1) (1 0)))
      (let* ((core (test-core 1 4
                              `((1 :fixnum-test 2 0 0 ,lo ,hi) (2 :branch-nil 2 fail)
                                (3 :constant 1 ,limit) (4 :branch-eq ,@operands equal)
                                (5 :copy 3 0) (6 :return 3)
                                (7 :label equal) (8 :copy 3 0) (9 :return 3)
                                (10 :label fail) (11 :return 0))))
             (cfg (build-loop-ssa core 11 1))
             (inputs (range-analysis-inputs (analyze-ranges cfg))))
        (assert (equal (cons low high) (first (gethash (range-site cfg 5) inputs))))
        (assert (equal (cons limit limit) (first (gethash (range-site cfg 8) inputs))))))))

;; A checked initial value and a zero exit preserve the index bounds
;; through a decrement. An OSR transfer can bypass the initial check.
(dolist (step '(1 2 -1))
  (let* ((core (test-core 1 4
                          `((1 :fixnum-test 2 0 0 0 100) (2 :branch-nil 2 fail)
                            (3 :label head) (4 :poll)
                            (5 :fixnum-test 2 0 0 0 100) (6 :branch-nil 2 fail)
                            (7 :constant 1 0) (8 :branch-eq 0 1 done)
                            (9 :constant 3 ,step) (10 :sub 0 0 3) (11 :jump head)
                            (12 :label done) (13 :return 0)
                            (14 :label fail) (15 :return 0))))
         (cfg (build-loop-ssa core 11 1))
         (test (range-site cfg 5))
         (range (first (gethash test (range-analysis-inputs (analyze-ranges cfg)))))
         (import (analyze-ranges cfg :unknown-entries (list (at-site cfg 4)))))
    (assert (eq (= step 1) (equal range '(0 . 100))))
    (assert (null (first (gethash test (range-analysis-inputs import)))))))

;; Equality supplies a candidate bound, never a promise. A unit
;; stride can prove it inductively. Overshoot and wrong direction
;; must still admit bignums. An equal start skips the body entirely.
(dolist (case '((0 11 1 (0 . 10)) (11 0 -1 (1 . 11))
                (0 11 2 nil) (11 0 -2 nil) (0 11 -1 nil) (11 11 1 nil)))
  (destructuring-bind (start limit step expected) case
    (let* ((core (test-core 0 3
                            `((1 :constant 0 ,start) (2 :constant 1 ,limit) (3 :constant 2 ,step)
                              (4 :label head) (5 :poll) (6 :branch-eq 0 1 done)
                              (7 :add 0 0 2) (8 :jump head) (9 :label done) (10 :return 0))))
           (cfg (build-loop-ssa core 11 1))
           (analysis (analyze-ranges cfg))
           (add (range-site cfg 7)))
      (assert (equal expected (first (gethash add (range-analysis-inputs analysis)))))
      (assert (eq (not (null expected)) (gethash add (range-analysis-safe analysis))))
      (when (= start limit)
        (assert (not (nth-value 1 (gethash add (range-analysis-inputs analysis)))))))))

;; An invariant runtime limit is an interval, not a singleton.
;; Only a unit step from the right side of every possible limit
;; justifies bounding the continuing edge. An imported counter has
;; no such relationship to the limit.
(dolist (case '((0 1 (0 . 99)) (100 -1 (1 . 100))
                (0 2 nil) (0 -1 nil) (50 1 nil) (100 -2 nil)))
  (destructuring-bind (start stride expected) case
    (dolist (args '((1 0) (0 1)))
      (let ((core (test-core 1 4
                             `((1 :fixnum-test 2 0 0 0 100) (2 :branch-nil 2 fail)
                               (3 :constant 1 ,start) (4 :constant 3 ,stride)
                               (5 :label head) (6 :poll) (7 :branch-eq ,@args done)
                               (8 :add 1 1 3) (9 :jump head)
                               (10 :label done) (11 :return 1)
                               (12 :label fail) (13 :return 0)))))
        (multiple-value-bind (cfg loops analysis) (build-analyzed-ssa core 11 1)
          (let* ((add (range-site cfg 8))
                 (import (analyze-ranges cfg :regions loops :unknown-entries (mapcar #'natural-loop-header loops))))
            (assert (equal expected (first (gethash add (range-analysis-inputs analysis)))))
            (assert (eq (not (null expected)) (gethash add (range-analysis-safe analysis))))
            (assert (not (gethash add (range-analysis-safe import))))))))))

;; A checked size is nonnegative. Even at the largest fixnum length,
;; the counter at the increment is strictly smaller.
(dolist (query '((:array-size 1 0) (:vector-call 1 :length 0)))
  (let ((core (test-core 1 4
                         `((1 ,@query) (11 :copy 1 1) (2 :constant 2 0) (3 :constant 3 1)
                           (4 :label head) (5 :poll) (6 :branch-eq 2 1 done)
                           (7 :add 2 2 3) (8 :jump head)
                           (9 :label done) (10 :return 2)))))
    (multiple-value-bind (cfg loops analysis) (build-analyzed-ssa core 11 1)
      (declare (ignore loops))
      (let ((add (range-site cfg 7)))
        (assert (equal (cons 0 (1- +fix-high+))
                       (first (gethash add (range-analysis-inputs analysis)))))
        (assert (gethash add (range-analysis-safe analysis)))))))

;; A redefined limit or a path that bypasses the equality test
;; invalidates the unit-stride argument even with a checked start.
(dolist (variant '(:change :bypass))
  (let ((core (test-core 2 5
                         `((1 :fixnum-test 2 0 0 0 100) (2 :branch-nil 2 fail)
                           (3 :constant 2 0) (4 :constant 3 1) (5 :label head) (6 :poll)
                           ,@(when (eq variant :bypass) '((7 :branch-nil 1 advance)))
                           (8 :branch-eq 2 0 done) (9 :label advance)
                           (10 :add 2 2 3)
                           ,@(when (eq variant :change) '((11 :copy 0 1)))
                           (12 :jump head) (13 :label done) (14 :return 2)
                           (15 :label fail) (16 :return 0)))))
    (multiple-value-bind (cfg loops analysis) (build-analyzed-ssa core 11 1)
      (declare (ignore loops))
      (assert (not (gethash (range-site cfg 10) (range-analysis-safe analysis)))))))

;; The entry value is exact only until the backedge becomes executable.
;; Widening must forget that singleton and narrowing must recover 0..10.
(multiple-value-bind (cfg loops analysis)
    (build-analyzed-ssa
     (test-core 0 3 '((1 :constant 0 0) (2 :constant 1 10) (3 :constant 2 1)
                      (4 :label head) (5 :poll) (6 :exit-ge 0 1 done)
                      (7 :add 0 0 2) (8 :jump head) (9 :label done) (10 :return 0))) 11 1)
  (assert (= 1 (length loops)))
  (flet ((input (id) (first (gethash (range-site cfg id) (range-analysis-inputs analysis)))))
    (assert (equal '(0 . 10) (input 6)))
    (assert (equal '(0 . 9) (input 7)))
    (assert (equal '(10 . 10) (input 10))))
  (assert (gethash (range-site cfg 7) (range-analysis-safe analysis)))
  (assert (zerop (hash-table-count (range-analysis-constants analysis))))
  (verify-cfg-ssa cfg))

(defun shifted-loop-core (variant)
  (test-core 1 8
    `((1 :constant 1 1) (2 :constant 2 ,(if (eq variant :overflow) +fix-high+ 0))
      (3 :label head) (4 :poll)
      ,@(when (eq variant :bypass) '((5 :branch-nil 0 body)))
      (6 :copy 3 1) (7 :constant 4 ,(if (eq variant :long) 1000 16))
      (8 :branch-real-ge 3 4 done) (9 :label body)
      (10 :constant 4 1) (11 :logand 5 0 4) (12 :logior 6 2 ,(if (eq variant :unknown) 0 5))
      (13 :constant 7 2) (14 :integer-product 2 6 7)
      (15 :add 1 1 ,(if (eq variant :stride) 7 4))
      (16 :jump head) (17 :label done) (18 :return 2))))

;; Each trip appends one bit and shifts once. Counter and accumulator
;; are separate phis. OSR can import an unrelated accumulator.
(dolist (variant '(nil :long :bypass :stride :unknown :overflow :osr))
  (multiple-value-bind (cfg regions) (build-loop-ssa (shifted-loop-core variant) 11 1)
    (let* ((imports (when (eq variant :osr) (list (natural-loop-header (first regions)))))
           (analysis (analyze-ranges cfg :regions regions :unknown-entries imports))
           (args (gethash (range-site cfg 14) (range-analysis-inputs analysis))))
      (assert (eql (product-left-shift (first args) (second args)) (unless variant 1))))))

;; FIRST <- 2 * (FIRST + table[i]). Each checked read may produce
;; a different word, even when the table itself is invariant.
(dolist (variant '(:octet :word :boxed :unknown :osr :overflow))
  (multiple-value-bind (cfg regions)
      (build-loop-ssa
       (test-core 1 8
         `((1 :constant 1 1) (2 :constant 2 0) (3 :label head) (4 :poll)
           (5 :constant 3 ,(if (eq variant :overflow) 60 16)) (6 :exit-ge 1 3 done)
           (7 :aref 4 0 1) (8 :add 5 2 4) (9 :constant 6 2)
           (10 :integer-product 2 5 6) (11 :constant 7 1) (12 :add 1 1 7)
           (13 :jump head) (14 :label done) (15 :return 2))) 11 1)
    (setf (instruction-layout-hint (range-site cfg 7))
          (case variant
            (:octet egcl.abi::+octet-vector-layout+)
            (:boxed egcl.abi::+simple-vector-layout+)
            (:unknown nil)
            (t egcl.abi::+u16-vector-layout+)))
    (let* ((imports (when (eq variant :osr) (list (natural-loop-header (first regions)))))
           (analysis (analyze-ranges cfg :regions regions :unknown-entries imports))
           (inputs (range-analysis-inputs analysis))
           (args (gethash (range-site cfg 10) inputs))
           (maximum (case variant (:octet 255) (:word 65535))))
      (assert (eql (product-left-shift (first args) (second args)) (when maximum 1)))
      (when maximum
        (assert (gethash (range-site cfg 8) (range-analysis-safe analysis)))
        (assert (equal (first (gethash (range-site cfg 8) inputs))
                       (cons 0 (* maximum (- (ash 1 16) 2)))))))))

;; With stride two a near-limit trip can overflow even under i < limit.
(multiple-value-bind (cfg loops analysis)
    (build-analyzed-ssa
     (test-core 1 3 '((1 :constant 1 0) (2 :constant 2 2) (3 :label head)
                      (4 :exit-ge 1 0 done) (5 :add 1 1 2) (6 :jump head)
                      (7 :label done) (8 :return 1))) 11 1)
  (declare (ignore loops))
  (assert (not (gethash (range-site cfg 5) (range-analysis-safe analysis)))))

;; The full group tightens both ends. The short path still needs
;; overflow checks for a stride greater than one.
(multiple-value-bind (cfg loops analysis)
    (build-analyzed-ssa
     (test-core 2 4 '((1 :constant 2 4) (2 :exit-ge 0 1 done)
                      (3 :short-group 0 1 short) (4 :add 3 0 2)
                      (5 :sub 3 1 2) (6 :jump done)
                      (7 :label short) (8 :add 3 0 2)
                      (9 :label done) (10 :return 0))) 11 1)
  (declare (ignore loops))
  (flet ((safe (id) (gethash (range-site cfg id) (range-analysis-safe analysis))))
    (assert (safe 4))
    (assert (safe 5))
    (assert (not (safe 8)))))

;; Rotation moves the four-element proof to the taken edge. The
;; fallthrough can have just one element left, even at MAX-FIXNUM.
(multiple-value-bind (cfg loops analysis)
    (build-analyzed-ssa
     (test-core 2 4 '((1 :constant 2 4) (2 :exit-ge 0 1 done)
                      (3 :full-group 0 1 full) (4 :add 3 0 2)
                      (5 :jump done) (6 :label full) (7 :add 3 0 2)
                      (8 :sub 3 1 2) (9 :label done) (10 :return 0))) 11 1)
  (declare (ignore loops))
  (flet ((safe (id) (gethash (range-site cfg id) (range-analysis-safe analysis))))
    (assert (not (safe 4)))
    (assert (safe 7))
    (assert (safe 8))))

;; An impossible arm cannot contaminate the phi at a later join.
(multiple-value-bind (cfg loops analysis)
    (build-analyzed-ssa
     (test-core 1 3 '((1 :constant 1 0) (2 :constant 2 1) (3 :exit-ge 1 2 dead)
                      (4 :jump join) (5 :label dead) (6 :copy 1 0)
                      (7 :label join) (8 :add 0 1 2) (9 :return 0))) 11 1)
  (declare (ignore loops))
  (assert (not (nth-value 1 (gethash (range-site cfg 6) (range-analysis-inputs analysis)))))
  (assert (= 1 (gethash (range-site cfg 8) (range-analysis-constants analysis)))))

;; Compare the arithmetic proofs with exact target bounds, including
;; both signs of overflow and bitwise operations on negative values.
(let ((points (list +fix-low+ (1+ +fix-low+) -2 -1 0 1 2 (1- +fix-high+) +fix-high+)))
  (dolist (x points)
    (dolist (y points)
      (dolist (op '(:add :sub :logand))
        (let ((exact (ecase op (:add (+ x y)) (:sub (- x y)) (:logand (logand x y)))))
          (multiple-value-bind (range safe) (arithmetic-proof op (cons x x) (cons y y))
            (assert (eq safe (typep exact '(signed-byte 63))))
            (if safe (assert (equal range (cons exact exact))) (assert (null range))))))
      (dolist (gap '(1 4))
        (multiple-value-bind (a b)
            (comparison-ranges :next (cons x x) (cons y y) nil gap)
          (if (<= (+ x gap) y)
              (assert (and (equal a (cons x x)) (equal b (cons y y))))
              (assert (not (or a b)))))))))

;; One endpoint escaping the fixnum domain invalidates the result tag.
;; In particular, a later addition of zero cannot use unchecked arithmetic.
(dolist (range (list (cons +fix-low+ -1) (cons 1 +fix-high+)))
  (multiple-value-bind (result safe) (arithmetic-proof :add range range)
    (assert (not (or result safe)))
    (assert (not (nth-value 1 (arithmetic-proof :add result '(0 . 0)))))))

;; Fold through a poll and leave the final unknown addition checked.
(let* ((ops '((1 :constant 1 7) (2 :constant 2 7) (3 :sub 1 1 2)
              (4 :poll) (5 :constant 2 1) (6 :add 1 1 2)
              (7 :add 0 0 1) (8 :return 0)))
       (cfg (build-loop-ssa (test-core 1 3 ops) 11 1))
       (unknown (range-site cfg 7)))
  (setf (instruction-tag-hint unknown) '((0 0)))
  (let ((analysis (analyze-ranges cfg)))
    (assert (not (gethash unknown (range-analysis-safe analysis))))
    (egcl.abi::save-test "RANGES-T1" 11 1 1 3 ops)
    (dolist (enabled '(nil t))
      (multiple-value-bind (body homes) (project-test-graph cfg (and enabled analysis))
        (assert (= (if enabled 1 2) (count :add body :key #'second)))
        (assert (= (if enabled 0 1) (count :sub body :key #'second)))
        (assert (= 1 (count :poll body :key #'second)))
        (egcl.abi::save-test (if enabled "RANGES-ON" "RANGES-OFF") 11 1 1 homes body)))))

;; A miss leaves DST untouched. Only the separate success definition
;; has a fixnum proof, even with an observed pair of fixnum operands.
(multiple-value-bind (cfg loops analysis)
    (build-analyzed-ssa (test-core 2 2 '((1 :fixnum-add 0 0 1 slow)
                                         (2 :return 0) (3 :label slow) (4 :return 0))) 11 1)
  (declare (ignore loops))
  (let ((inputs (range-analysis-inputs analysis)))
    (assert (equal (fix-range) (first (gethash (range-site cfg 2) inputs))))
    (assert (null (first (gethash (range-site cfg 4) inputs))))))

;; Enumerate short signed intervals. Check every concrete pair against
;; the two comparison successors and all three arithmetic intervals.
(loop for low from -4 to 4 do
  (loop for high from low to 4 for left = (cons low high) do
    (loop for lo from -4 to 4 do
      (loop for hi from lo to 4 for right = (cons lo hi) do
        (loop for x from low to high do
          (loop for y from lo to hi do
            (multiple-value-bind (a b)
                (comparison-ranges (if (< x y) :next :exit) left right nil)
              (assert (and (<= (car a) x (cdr a)) (<= (car b) y (cdr b)))))
            (dolist (op '(:add :sub :logand))
              (multiple-value-bind (range safe) (arithmetic-proof op left right)
                (let ((value (ecase op (:add (+ x y)) (:sub (- x y)) (:logand (logand x y)))))
                  (assert (and safe (<= (car range) value (cdr range)))))))))))))
(format t "SSA fixnum ranges, edge refinement and checked folding passed.~%")

;; A successful test returns its supplied truth value. NIL still
;; takes the fallback, which can replace the byte with any object.
(dolist (truth '((:symbol 2 0) (:nil 2) (:copy 2 0)))
  (let* ((core (test-core 1 6
                 `((1 :constant 1 255) (2 ,@truth)
                   (3 :fixnum-test 3 1 2 0 255) (4 :branch-nil 3 miss)
                   (5 :jump join) (6 :label miss) (7 :copy 1 0)
                   (8 :label join) (9 :constant 4 1) (10 :add 5 1 4) (11 :return 5))))
         (cfg (build-loop-ssa core 11 1))
         (analysis (analyze-ranges cfg))
         (add (range-site cfg 10)))
    (assert (eq (eq (first truth) :symbol) (gethash add (range-analysis-safe analysis))))))

;; Constant division is monotone. A remainder keeps the dividend's sign
;; for REM and is never negative for MOD, even at the fixnum limits.
(flet ((range (kind divisor lo hi)
         (instruction-range (make-instruction :op :divide-immediate :immediate (list kind divisor))
                            (list (and lo (cons lo hi))) nil)))
  (assert (equal '(-3 . 1) (range :truncate 7 -21 13)))
  (assert (equal '(-4 . 1) (range :floor 7 -22 13)))
  (assert (equal '(-6 . 6) (range :rem 7 -22 13)))
  (assert (equal '(-2 . 3) (range :rem 7 -2 3)))
  (assert (equal '(0 . 6) (range :mod 7 -1 3)))
  (assert (equal '(0 . 3) (range :mod 7 0 3)))
  (assert (equal (cons (floor +fix-low+ 10) (floor +fix-high+ 10)) (range :floor 10 nil nil))))

(flet ((range (kind lo hi)
         (instruction-range (make-instruction :op :bit-measure :immediate kind) (list (and lo (cons lo hi))) nil)))
  (assert (equal '(0 . 8) (range :logcount 0 255)))
  (assert (equal '(0 . 9) (range :integer-length -257 255)))
  (assert (equal '(0 . 62) (range :logcount nil nil))))

(assert (equal '(0 . 2) (instruction-range (make-instruction :op :literal-test :immediate '(65)) '(nil) nil)))

(flet ((range (kind value divisor)
         (instruction-range (make-instruction :op :fixnum-divide :immediate kind) (list value divisor) nil)))
  (assert (equal '(0 . 100) (range :truncate '(5 . 100) '(1 . 9))))
  (assert (equal '(-7 . 0) (range :floor '(-7 . -2) '(1 . 9))))
  (assert (equal '(-7 . 8) (range :rem '(-7 . 100) '(1 . 9))))
  (assert (equal '(0 . 8) (range :mod '(-7 . 3) '(1 . 9))))
  (assert (equal '(0 . 3) (range :mod '(0 . 3) nil)))
  (assert (equal (fix-range +fix-low+ +fix-high+) (range :floor nil nil))))

;; LOGAND, LOGIOR and LOGXOR bounds are exact (Hacker's Delight 4-3),
;; for either sign and across zero.
(flet ((brute (op x y)
         (let (lo hi)
           (loop for i from (car x) to (cdr x) do
             (loop for j from (car y) to (cdr y) do
               (let ((v (ecase op (:logand (logand i j)) (:logior (logior i j)) (:logxor (logxor i j)))))
                 (setf lo (min (or lo v) v) hi (max (or hi v) v)))))
           (cons lo hi))))
  ;; The least OR can be below both A OR C and the larger minimum:
  ;; 9 OR 8 = 9 although 9 OR 4 = 13.
  (assert (equal (bitwise-range :logior '(9 . 12) '(4 . 13)) '(9 . 15)))
  (loop for a from -6 to 6 do
    (loop for b from a to 6 do
      (loop for c from -6 to 6 do
        (loop for d from c to 6 do
          (dolist (op '(:logand :logior :logxor))
            (assert (equal (bitwise-range op (cons a b) (cons c d)) (brute op (cons a b) (cons c d)))))))))
  (dolist (x (list (cons +fix-low+ (+ +fix-low+ 3)) (cons (- +fix-high+ 3) +fix-high+) '(-2 . 1)))
    (dolist (y (list (cons +fix-low+ (+ +fix-low+ 2)) (cons (- +fix-high+ 2) +fix-high+) '(-1 . 2)))
      (dolist (op '(:logand :logior :logxor))
        (assert (equal (bitwise-range op x y) (brute op x y))))))
  ;; A literal mask and a nonnegative input, and two negative inputs.
  (assert (equal (car (multiple-value-list (numeric-range :logand '(-100 . -1) '(-8 . -8)))) '(-104 . -8)))
  (assert (equal (car (multiple-value-list (numeric-range :logand '(0 . 1000) '(-16 . -16)))) '(0 . 992))))
