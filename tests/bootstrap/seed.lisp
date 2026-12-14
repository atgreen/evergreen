;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Dual-use seed source, read by the target reader.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +bias+ 3)
  (defun bias-form (operator value)
    `(,operator ,value ,+bias+)))

(eval-when (:compile-toplevel)
  (defun compile-only () 911))

(defmacro with-bias (operator value)
  (bias-form operator value))

(defun add (a b) (+ a b))

(defun example (x)
  (if x
      (let ((biased (with-bias + x)))
        (funcall #'add biased 5))
      -7))

(defun endpoints (pair)
  (list (car pair) (cdr pair)))

#+egcl
(progn
  (eval-when (:compile-toplevel) (defmacro bias () 3))
  (defun before-change () (bias))
  (eval-when (:compile-toplevel) (defmacro bias () 9))
  (defun after-change () (bias)))
