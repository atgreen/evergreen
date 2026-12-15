;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun range-site (cfg id)
  (find id (bb-instructions (at-site cfg id)) :key #'instruction-id))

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
