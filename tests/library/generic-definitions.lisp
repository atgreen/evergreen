;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun generic-error-kind (form) (handler-case (progn (eval form) :accepted) (program-error () :program) (error () :error)))
(defun keep-function (x) (1+ x))
(progn (defmacro keep-macro (x) x) t)
(mapcar #'generic-error-kind '((defgeneric keep-function ()) (defgeneric keep-macro ())))
(keep-function 2)
(mapcar #'generic-error-kind '((defgeneric bad-order (a b) (:argument-precedence-order a)) (defgeneric bad-doc () (:documentation "x") (:documentation "y")) (defgeneric bad-option (a) (:blah a))))
(progn (defgeneric method-doc (x) (:method ((x t)) (declare (optimize (speed 0))) "Doc" (declare (optimize (safety 3))) x)) (method-doc :ok))
(progn (defgeneric changing (x) (:method ((x symbol)) :stale) (:method ((x integer)) :old)) (defmethod changing ((x integer)) :independent) (defgeneric changing (x) (:method ((x t)) :new)) (list (changing 'x) (changing 3)))
(progn (defgeneric resizing (x) (:method (x) x)) t)
(let ((old #'resizing)) (eval '(defgeneric resizing (x y) (:method (x y) (list x y)))) (list (eq old #'resizing) (funcall old :a :b)))
(progn (defgeneric collect-tags (x) (:method-combination append)) (defmethod collect-tags append ((x symbol)) '(symbol)) (defmethod collect-tags append ((x t)) '(any)) (collect-tags 'x))
(progn (defgeneric collect-tags (x) (:method-combination append :most-specific-last)) (collect-tags 'x))
(progn (defgeneric need-primary (x) (:method-combination append) (:method :around ((x t)) '(skipped)) (:method append ((x integer)) '(primary))) (handler-case (need-primary 'x) (error () :missing)))
