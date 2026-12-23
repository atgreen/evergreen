;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defclass saved-slots () ((a :initarg :a) (b :initform 10) (c) (d :allocation :class :initform 11))) t)
(let ((x (make-instance 'saved-slots :a '(one two)))) (multiple-value-bind (make init) (make-load-form-saving-slots x :slot-names '(a c)) (let ((y (eval make))) (eval (subst y x init)) (list (slot-value y 'a) (slot-boundp y 'b) (slot-boundp y 'c) (slot-value y 'd)))))
(let ((x (make-instance 'saved-slots))) (setf (slot-value x 'a) x) (multiple-value-bind (make init) (make-load-form-saving-slots x) (let ((y (eval make))) (eval (subst y x init)) (list (eq (slot-value y 'a) y) (slot-value y 'b) (slot-boundp y 'c)))))
