;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Facts valid on successful speculative paths. An integer interval is
;;; an inclusive pair, a simple vector carries a minimum length, NIL is top.
(in-package #:egcl.xc)

(defconstant +fix-low+ -4611686018427387904)
(defconstant +fix-high+ 4611686018427387903)
(defun fix-range (&optional (lo +fix-low+) (hi +fix-high+))
  (if (<= +fix-low+ lo hi +fix-high+) (cons lo hi)
      (cons +fix-low+ +fix-high+)))
(defun integer-fact-p (x) (integerp (car x)))
(defun vector-fact-p (x) (eq (car x) :vector))

(defun merge-fact (old incoming &optional widen)
  ;; A growing induction range must converge even on an unbounded loop.
  (cond ((equal old incoming) old)
        ((and (integer-fact-p old) (integer-fact-p incoming))
         (fix-range (if (and widen (< (car incoming) (car old))) +fix-low+
                        (min (car old) (car incoming)))
                    (if (and widen (> (cdr incoming) (cdr old))) +fix-high+
                        (max (cdr old) (cdr incoming)))))
        ((and (vector-fact-p old) (vector-fact-p incoming))
         (cons :vector (min (cdr old) (cdr incoming))))))

(defun range-endpoint (op x y)
  ;; Keep the bound check itself in range, including subtraction of MIN.
  (ecase op
    (:add (when (if (minusp y) (>= x (- +fix-low+ y)) (<= x (- +fix-high+ y)))
            (+ x y)))
    (:sub (when (if (minusp y) (<= x (+ +fix-high+ y)) (>= x (+ +fix-low+ y)))
            (- x y)))))

(defun numeric-range (op left right)
  "Return the successful interval and whether overflow is impossible."
  (let ((a (if (integer-fact-p left) left (fix-range)))
        (b (if (integer-fact-p right) right (fix-range))))
    (when (eq op :logand)
      (return-from numeric-range
        (values (if (or (>= (car a) 0) (>= (car b) 0))
                    (fix-range 0 (min (if (minusp (car a)) +fix-high+ (cdr a))
                                      (if (minusp (car b)) +fix-high+ (cdr b))))
                    (fix-range)) t)))
    (let ((lo (range-endpoint op (car a) (if (eq op :add) (car b) (cdr b))))
          (hi (range-endpoint op (cdr a) (if (eq op :add) (cdr b) (car b)))))
      (if (and lo hi) (values (cons lo hi) t) (values (fix-range) nil)))))
