;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *n* 1)
  (defun value-at-expansion (x) (+ *n* x))
  (defmacro static-value (x) (list 'value-at-expansion x)))
(defmacro probe ()
  (let ((*n* 40) (*read-eval* nil))
    (flet ((value-at-expansion (x) (+ x 100)))
      (list 'quote
            (multiple-value-list
             (eval '(values (static-value 2) (value-at-expansion 3) *n*)))))))
(defun main () (probe))
