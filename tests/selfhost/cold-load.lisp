;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defparameter *v* 1)
(defvar *bound* nil)
(defvar *bound* (incf *v*))
(defvar *new*)
(defvar *new* (+ *v* 4))
(incf *v* 3)
(eval-when (:load-toplevel) (incf *v* 7))
(defparameter *a* (+ *v* 1))
(defun make-step (x)
  (lambda (d) (incf x d)))
(defun main (n)
  (let ((f (make-step n)))
    (values (funcall f *v*) (funcall f *new*) *bound* *a*)))
