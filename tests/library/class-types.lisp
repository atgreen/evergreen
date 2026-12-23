;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defclass type-name-probe () ((value :initarg :value)) (:default-initargs :value 23)) t)
(let ((class (find-class 'type-name-probe))) (setf (find-class 'type-name-probe) nil) (let ((obj (make-instance class))) (list (eq class (type-of obj)) (eq class (class-of obj)) (slot-value obj 'value))))
(progn (defclass anonymous-probe () ()) t)
(let ((class (find-class 'anonymous-probe))) (setf (class-name class) nil) (eq (type-of (make-instance class)) class))
(defun check-type-name (x type) (typep x type))
(restart-bind ((again #'identity)) (let ((r (find-restart 'again))) (list (check-type-name r 'restart) (check-type-name nil 'restart) (typep r (type-of r)))))
(handler-case (check-type-name nil '(function () t)) (error () :invalid))
(progn (define-condition simple-probe (condition) ()) t)
(let* ((c (make-condition 'simple-probe)) (class (class-of c))) (list (typep c 'condition) (eq (typep c 'standard-object) (subtypep class 'standard-object)) (or (not (typep class 'standard-class)) (typep c 'standard-object))))
(loop for (object type) in (list (list t 'boolean) (list 0 'bit) (list 1 'bit) (list 7 'unsigned-byte) (list most-positive-fixnum 'fixnum) (list (1+ most-positive-fixnum) 'unsigned-byte) (list (1+ most-positive-fixnum) 'bignum) (list #\Space 'standard-char) (list #\λ 'extended-char)) always (and (typep object (type-of object)) (subtypep (type-of object) type)))
(every (lambda (name) (typep (fdefinition name) 'standard-generic-function)) '(allocate-instance documentation add-method remove-method find-method method-qualifiers))
(progn (defclass documented-object () ()) (defmethod documentation ((object documented-object) (kind (eql 'test))) (declare (ignore object kind)) "custom") t)
(documentation (make-instance 'documented-object) 'test)
(progn (defclass doc-cell () ((doc :accessor doc-cell-value :initform nil))) (defmethod documentation ((cell doc-cell) (kind (eql t))) (doc-cell-value cell)) (defmethod (setf documentation) ((value string) (cell doc-cell) (kind (eql t))) (setf (doc-cell-value cell) value)) t)
(let ((cell (make-instance 'doc-cell))) (list (documentation cell t) (setf (documentation cell t) "custom") (doc-cell-value cell) (documentation cell t)))
(let ((name (gensym))) (list (setf (documentation name 'function) "text") (documentation name 'function) (setf (documentation name 'function) nil) (documentation name 'function)))
