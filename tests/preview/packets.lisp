;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun produce (x)
  (if (typep x '(integer 0 0))
      (values)
      (let ((y (+ x 1)))
        (values y x :third x y))))

(defun relay (x)
  (produce x))

(defun main (x)
  (if (typep x '(integer 0 10))
      (let ((a x)) (relay a))
      (values :outside x)))

(defun primary (x)
  (values (relay x) :done))

(defun bind-results (x)
  (multiple-value-bind (a b c d e f) (relay x)
    (values f e d c b a)))

(defun nested (x)
  (multiple-value-bind (a b)
      (if (typep x '(integer 0 0))
          (values 10 20 30)
          (multiple-value-bind (x y) (produce x)
            (values y x)))
    (+ a b)))

(defun recover-saved (x)
  (multiple-value-prog1 (values x 2 3 x) (+ x 1)))

(defun six (a b c d e f)
  (values f e d c b a))

(defun gather (x)
  (multiple-value-call #'six (values x) (values) (produce x)))

(defun nested-call (x)
  (multiple-value-bind (a b)
      (multiple-value-call #'six (values 1 2)
        (multiple-value-call #'values (values 3 4) (values 5 x)))
    (+ a b)))

(defun no-args () (values :empty :second))
(defun empty-call () (multiple-value-call #'no-args))
(defun excess () (multiple-value-call #'six (values 1 2 3 4) (values 5 6 7)))

(defun select-result (i)
  (nth-value i (relay 41)))

(defun apply-six (xs)
  (apply #'six (values 1 99) (values) xs))

(defun apply-empty ()
  (apply 'no-args nil))

(defun apply-excess ()
  (apply #'six 1 2 3 4 (list 5 6 7)))

(defun apply-results ()
  (apply-six (list 3 4 5 6)))

(defun apply-improper ()
  (apply #'six 1 2 3 4 5 6 7 (cons 8 0)))
