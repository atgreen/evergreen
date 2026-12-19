;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; CALL-NEXT-METHOD through prebuilt next-method objects (eg2-zt7e.65):
;;; primary, :AROUND, :BEFORE and :AFTER chains of unary, binary and
;;; ternary generics, with replacement arguments, #'CALL-NEXT-METHOD,
;;; assigned parameters, EQL methods and calls repeated past the caches.
(progn (defclass nm-a () ((v :initform 1))) (defclass nm-b (nm-a) ()) (defclass nm-c (nm-b) ()) (defvar *nm-log* nil) t)
(progn (defgeneric nm-1 (x)) (defmethod nm-1 ((x t)) (list :t)) (defmethod nm-1 ((x nm-a)) (cons :a (call-next-method))) (defmethod nm-1 ((x nm-b)) (cons :b (call-next-method))) (defmethod nm-1 :around ((x nm-c)) (cons :around (call-next-method))) (defmethod nm-1 :before ((x nm-b)) (push :before *nm-log*)) (defmethod nm-1 :after ((x nm-a)) (push :after *nm-log*)) t)
(let ((r nil)) (dotimes (i 100) (setf r (list (nm-1 (make-instance 'nm-a)) (nm-1 (make-instance 'nm-b)) (nm-1 (make-instance 'nm-c)) (nm-1 3)))) (list r (length *nm-log*) (subseq *nm-log* 0 3)))
(progn (defgeneric nm-2 (x y)) (defmethod nm-2 ((x nm-a) y) (list :a y)) (defmethod nm-2 ((x nm-b) y) (cons :b (call-next-method))) (defmethod nm-2 :around ((x nm-b) y) (if (eql y 0) (call-next-method x 99) (call-next-method))) t)
(let ((r nil)) (dotimes (i 100) (setf r (list (nm-2 (make-instance 'nm-b) 1) (nm-2 (make-instance 'nm-c) 0) (nm-2 (make-instance 'nm-a) 2)))) r)
(progn (defgeneric nm-3 (x y z)) (defmethod nm-3 ((x integer) (y t) (z t)) (list x y z)) (defmethod nm-3 ((x (eql 5)) y z) (cons :five (call-next-method))) (defmethod nm-3 :around ((x number) y (z string)) (cons :str (call-next-method))) t)
(let ((r nil)) (dotimes (i 100) (setf r (list (nm-3 1 2 3) (nm-3 5 2 3) (nm-3 5 2 "s") (nm-3 4 2 "s")))) r)
(progn (defgeneric nm-f (x)) (defmethod nm-f ((x t)) (list :t x)) (defmethod nm-f ((x integer)) (let ((f #'call-next-method)) (list (funcall f) (funcall f (1+ x)) (next-method-p)))) t)
(let ((r nil)) (dotimes (i 100) (setf r (nm-f 7))) r)
(progn (defgeneric nm-s (x)) (defmethod nm-s ((x t)) x) (defmethod nm-s ((x integer)) (setq x (* x 10)) (list x (call-next-method))) t)
(let ((r nil)) (dotimes (i 100) (setf r (nm-s 7))) r)
(progn (defgeneric nm-r (x)) (defmethod nm-r ((x t)) (list :t x)) (defmethod nm-r ((x integer)) (call-next-method (+ x 4))) t)
(let ((r nil)) (dotimes (i 100) (setf r (nm-r 1))) r)
(progn (defgeneric nm-k (x &key)) (defmethod nm-k ((x t) &key (k 0)) (list x k)) (defmethod nm-k ((x integer) &key k) (cons k (call-next-method))) (defmethod nm-k :around ((x integer) &key) (call-next-method x :k 9)) t)
(let ((r nil)) (dotimes (i 100) (setf r (list (nm-k 1) (nm-k 2 :k 3) (nm-k :a :k 4)))) r)
(progn (defgeneric nm-v (x)) (defmethod nm-v ((x t)) (values 1 2 3)) (defmethod nm-v ((x nm-a)) (call-next-method)) (defmethod nm-v :after ((x nm-a)) (values 4 5)) (defmethod nm-v :around ((x nm-b)) (multiple-value-call #'list (call-next-method))) t)
(let ((r nil)) (dotimes (i 100) (setf r (list (multiple-value-list (nm-v (make-instance 'nm-a))) (nm-v (make-instance 'nm-b))))) r)
(progn (defmethod nm-1 ((x nm-c)) (cons :c (call-next-method))) (list (nm-1 (make-instance 'nm-c)) (nm-1 (make-instance 'nm-b))))
(progn (defclass nm-a () ((v :initform 1) (w :initform 2))) (list (nm-1 (make-instance 'nm-c)) (nm-2 (make-instance 'nm-b) 1)))
