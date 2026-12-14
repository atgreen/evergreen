;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)
(declaim (notinline rounded-product))
(defun rounded-product (x y) (* x y))
(defun check-float (one epsilon)
  ;; A contracted product-minus-one would give -epsilon^2.
  (let ((x (+ one epsilon)) (y (- one epsilon)))
    (assert (= one (rounded-product x y)))
    (assert (zerop (- (* x y) one)))
    (assert (minusp (float-sign (- (float 0 one)))))
    (let ((large (scale-float one (1+ (float-digits one)))))
      (assert (zerop (- (+ large one) large))))))
(check-float 1f0 (scale-float 1f0 -13))
(check-float 1d0 (scale-float 1d0 -27))
(format t "Floating-point reference passed.~%")
