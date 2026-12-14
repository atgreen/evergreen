;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun numeric-operations (x y)
    (let ((ratio (/ x y)) (z (complex x y)))
      (list (min x y 99) (max x y -1) (abs (- x y)) (minusp (- x y))
            (gcd x y) (integer-length y) (mod y x) (ceiling y x) (/= x y)
            (logxor) (logxor -9) (logxor -1 x) (apply #'logxor (list x y 3))
            (logxor most-positive-fixnum most-negative-fixnum)
            (numerator ratio) (denominator ratio)
            (complexp z) (realpart z) (imagpart z)))))
(defmacro during-expansion () (list 'quote (numeric-operations 6 8)))
(defun main () (values (during-expansion) (numeric-operations 6 8)))
