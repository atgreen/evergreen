;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun parts (x)
  (list (numerator x) (denominator x) (typep x 'ratio)))

(defun main ()
  (let* ((x (/ -4 -6)) (y (/ -4 9)) (z (/ x y)))
    (values (parts -6/9) (parts #xA/B) (parts x) (parts y) (parts z) (parts (/ x))
            (parts (/ 36 -2 3)) (parts (/ 0 y)) (parts (apply #'/ '(8 2 3)))
            (eql z (/ (numerator z) (denominator z))))))
