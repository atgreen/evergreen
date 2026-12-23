;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun check-definition-error (form)
  (handler-case (progn (eval form) :accepted) (program-error () :program) (error () :error)))
(mapcar #'check-definition-error '((defclass dup-slot () (x (x))) (defclass dup-init () ((x :initform nil :initform 4))) (defclass dup-alloc () ((x :allocation :class :allocation :instance))) (defclass dup-type () ((x :type t :type t))) (defclass dup-doc () ((x :documentation "a" :documentation "b"))) (defclass invalid-option () () (:bogus t)) (defclass invalid-slot () ((x :bogus t)))))
(let ((i 0)) (flet ((next () (incf i))) (defclass closed-slot () ((x :initform (next) :initarg :x :accessor closed-x) (y :initarg :y :reader closed-y)) (:default-initargs :y (next)))) (let ((one (make-instance 'closed-slot)) (two (make-instance 'closed-slot :x 20))) (list (closed-x one) (closed-y one) (closed-x two) (closed-y two) i)))
(let ((v 17)) (defclass closed-shared () ((x :initform v :allocation :class))) (slot-value (make-instance 'closed-shared) 'x))
(let ((count 0)) (defclass closed-counter () ((x :initform (incf count)))) (let ((o (allocate-instance (find-class 'closed-counter)))) (list count (slot-value (shared-initialize o t) 'x) count)))
