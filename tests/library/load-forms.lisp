;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defclass lf-thing () ((name :initarg :name :reader lf-thing-name))) t)
(progn (defmethod make-load-form ((x lf-thing) &optional env) (declare (ignore env)) `(make-instance 'lf-thing :name ',(lf-thing-name x))) t)
(progn (defmacro lf-literal (name) (make-instance 'lf-thing :name name)) t)
(progn (defmacro lf-quoted (name) `(quote ,(make-instance 'lf-thing :name name))) t)
(progn (defun lf-1 () (lf-thing-name (lf-literal :alpha))) (defun lf-2 () (lf-literal :beta)) t)
(list (lf-1) (eq (lf-2) (lf-2)) (lf-thing-name (lf-quoted :gamma)))
(let ((plist (list :a 1 :b 2 :c 3))) (list (remf plist :b) plist (remf plist :a) plist (remf plist :zz) plist))
(let ((v (vector (list :x 1 :y 2)))) (list (remf (aref v 0) :x) (aref v 0)))
(progn (defclass lf-base () ()) t)
(progn (setf (find-class 'lf-alias) (find-class 'lf-base)) t)
(list (eq (find-class 'lf-alias) (find-class 'lf-base)) (class-name (class-of (make-instance 'lf-alias))))
(progn (setf (find-class 'lf-alias) nil) (find-class 'lf-alias nil))
(progn (defun lf-check (x) (assert (numberp x) (x) "~S is not a number" x) x) (lf-check 4))
(handler-case (lf-check :no) (error () :signalled))
(list (>= lambda-parameters-limit 50) (>= multiple-values-limit 20) (<= lambda-parameters-limit call-arguments-limit))
