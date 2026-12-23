;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((fn (lambda (x) x))) (list (eq fn (coerce fn 'function)) (eq fn (coerce fn t)) (eq fn (coerce fn (class-of fn)))))
(list (eq (symbol-function 'car) (coerce 'car 'function)) (funcall (coerce '(lambda (x) (1+ x)) 'function) 41))
(progn (defun (setf coerce-slot) (value cell) (setf (car cell) value)) t)
(let ((v (list 1))) (funcall (coerce '(setf coerce-slot) 'function) 42 v) (car v))
(mapcar (lambda (s) (handler-case (coerce s 'function) (error () :bad))) '(if when nonexistent-function))
(list (coerce 'a 'character) (coerce "a" 'character) (coerce #\Q 'character))
(list (coerce '(a b) (find-class 'vector)) (coerce 3 'integer) (coerce 1/2 'complex) (coerce 1.0 'complex))
(let ((a (list 1 2 3))) (list (eq a (coerce a (type-of a))) (eq a (coerce a (class-of a)))))
(mapcar (lambda (a) (list (typep a (type-of a)) (eq a (coerce a (type-of a))))) (list (make-array '(2 2) :adjustable t) (make-array '(2 2) :displaced-to (make-array 4)) (make-array nil :adjustable t)))
