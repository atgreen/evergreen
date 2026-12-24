;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :native-code-test (:use :cl))
(in-package :native-code-test)

;; A double before a tagged field changes the physical slot index only
;; on targets that store doubles in a separate suffix.
(defstruct sample (weight 1d0 :type double-float) (count 0 :type fixnum))
(defstruct (reading (:include sample)) label)
(let* ((item (make-reading :label (list :kept)))
       (copy (copy-reading item)))
  (setf (sample-weight copy) 2.5d0)
  (egcl-ext:atomic-incf (sample-count copy))
  (egcl-ext:gc :full t)
  (assert (= 2.5d0 (sample-weight copy)))
  (assert (= 1 (sample-count copy)))
  (assert (equal '(:kept) (reading-label copy)))
  (assert (= 1d0 (sample-weight item)))
  (assert (zerop (sample-count item))))

;; Exercise both operand positions after the arithmetic helper returns.
(defun add (x y) (+ x y))
(defun subtract (x y) (- x y))
(defun multiply (x y) (* x y))
(dolist (fn (list #'add #'subtract #'multiply))
  (dolist (args '((:bad 1) (1 :bad)))
    (assert (eq :bad (handler-case (apply fn args)
                       (type-error (c) (type-error-datum c)))))))
(assert (= (add most-positive-fixnum 1) (1+ most-positive-fixnum)))

;; Force collection while Lisp is handling a failed native list access.
(defun head-of (x) (car x))
(defun tail-of (x) (cdr x))
(dolist (fn (list #'head-of #'tail-of))
  (let ((bad (vector :bad)))
    (assert (eq bad
                (handler-case
                    (handler-bind ((type-error (lambda (c)
                                                 (declare (ignore c))
                                                 (egcl-ext:gc :full t))))
                      (funcall fn bad))
                  (type-error (c) (type-error-datum c)))))))
(write-line "NATIVE-CODE-PASS")
