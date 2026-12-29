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
(progn (deftype coerce-real () 'double-float) (deftype coerce-range (low) (list 'single-float low '*)) (deftype coerce-doubles () '(simple-array double-float (*))) (deftype coerce-char () 'character) (deftype coerce-list () 'list) t)
(list (coerce 1 'coerce-real) (coerce 1/2 '(coerce-range 0.0)) (coerce "a" 'coerce-char) (coerce #(1 2) 'coerce-list) (coerce 1 '(complex coerce-real)))
(let ((v (coerce '(1d0 2d0) 'coerce-doubles))) (list v (array-element-type v) (eq v (coerce v 'coerce-doubles))))
(mapcar (lambda (type) (coerce 1 type)) '((double-float 0d0 *) (double-float) (single-float 0.0 1.0) (or double-float) (float 0.0 2.0) coerce-real))
(mapcar (lambda (type) (handler-case (coerce 5 type) (type-error () :type-error))) '((double-float 0d0 1d0) (coerce-range 6.0)))
(list (concatenate 'coerce-list "ab" #(1)) (map 'coerce-doubles #'float #(1d0)) (merge 'coerce-list (list 1 3) (list 2) #'<))
