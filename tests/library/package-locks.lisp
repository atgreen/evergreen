;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; COMMON-LISP is locked (CLHS 11.1.2.1.2): assigning a value to one of
;;; its non-variable symbols, or redefining or removing one of its
;;; functions or macros, signals a PACKAGE-ERROR. Its variables still
;;; take values, and methods may still be added to its generic functions.
(handler-case (progn (setf (symbol-value 'lambda) 1) :allowed) (package-error () :locked))
(handler-case (progn (set 'car 1) :allowed) (package-error () :locked))
(handler-case (let ((*error-output* (make-broadcast-stream))) (eval '(setq lambda 1)) :allowed) (package-error () :locked))
(handler-case (let ((*error-output* (make-broadcast-stream))) (eval '(defun car (x) x)) :allowed) (package-error () :locked))
(handler-case (progn (eval '(defvar list 3)) :allowed) (package-error () :locked))
(handler-case (let ((*error-output* (make-broadcast-stream))) (eval '(defmacro car (x) x)) :allowed) (package-error () :locked))
(handler-case (progn (setf (fdefinition 'car) #'cdr) :allowed) (package-error () :locked))
(handler-case (progn (setf (macro-function 'when) (lambda (f e) (declare (ignore f e)) nil)) :allowed) (package-error () :locked))
(handler-case (progn (makunbound 'lambda) :allowed) (package-error () :locked))
(handler-case (progn (fmakunbound 'car) :allowed) (package-error () :locked))
(list (car '(1 2)) (when t 2))
(let ((car 1)) car)
(progn (setf (symbol-value '*print-base*) 10) (set '*read-base* 10) :allowed)
(progn (defclass pl-thing () ()) (defmethod print-object ((x pl-thing) stream) (write-string "#<a thing>" stream)) (prin1-to-string (make-instance 'pl-thing)))
(unless (fboundp 'car) (defun car (x) x))
(let ((f (compile nil '(lambda () (defun car (x) x))))) (handler-case (progn (funcall f) :allowed) (package-error () :locked)))
