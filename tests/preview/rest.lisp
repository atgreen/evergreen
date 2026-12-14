;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun collect-arguments (&rest arguments) arguments)

(defun sample (first &optional (next (+ first 1) supplied) &rest tail &aux (head (car tail)))
  (values first next supplied tail head))

(defun nested (x &optional (y (collect-arguments x x)) &rest tail)
  (values x y tail))

(defun observe-tail ()
  (declare (special tail))
  tail)

(defun dynamic (&rest tail)
  (declare (special tail))
  (observe-tail))

(defun main ()
  (values (collect-arguments)
          (collect-arguments nil 1 2 3)
          (apply #'collect-arguments 1 2 (list 3 4 5 6 7 8))
          (multiple-value-call #'dynamic (values 9 nil) (values) (values 10 11))))
