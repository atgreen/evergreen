;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; COPY-STRUCTURE makes a shallow copy of any structure, including one
;;; whose layout the copying session never saw (a structure from a
;;; compiled file, or one with raw DOUBLE-FLOAT slots).
(defstruct cs-base a (b 0 :type fixnum))
(defstruct (cs-child (:include cs-base)) (d 0d0 :type double-float) (e nil))
(let* ((x (make-cs-child :a (list 1) :b 2 :d 1.5d0 :e "e")) (y (copy-structure x))) (setf (cs-base-b y) 3 (cs-child-d y) 2.5d0) (list (eq x y) (eq (cs-base-a x) (cs-base-a y)) (cs-base-b x) (cs-base-b y) (cs-child-d x) (cs-child-d y) (type-of y) (cs-base-p y)))
(let ((path (merge-pathnames "egcl-copy-structure-test.lisp"))) (with-open-file (out path :direction :output :if-exists :supersede) (write-string "(defstruct cs-file x (y 0d0 :type double-float)) (defun cs-file-make () (make-cs-file :x 1 :y 2d0))" out)) (let ((fasl (let ((*error-output* (make-broadcast-stream))) (compile-file path :verbose nil :print nil)))) (load fasl) (delete-file path) (delete-file fasl) (let* ((x (funcall 'cs-file-make)) (y (copy-structure x))) (list (eq x y) (equalp x y) (funcall 'cs-file-y y)))))
(let ((v (loop for i below 100 collect (make-cs-base :a i)))) (loop repeat 100 do (setf v (mapcar #'copy-structure v))) (reduce #'+ v :key #'cs-base-a))
(handler-case (copy-structure (list 1)) (type-error (e) (type-error-datum e)))
