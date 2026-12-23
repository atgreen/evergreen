;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(mapcar (lambda (test) (hash-table-test (make-hash-table :test (symbol-function test)))) '(eq eql equal equalp))
(let ((h (make-hash-table :test 'equal :size 2 :rehash-size 2 :rehash-threshold 0.75))) (dotimes (i 300) (setf (gethash (list i) h) i)) (list (hash-table-count h) (gethash '(299) h) (hash-table-rehash-size h) (hash-table-rehash-threshold h)))
(mapcar (lambda (fn) (handler-case (funcall fn 'bad) (type-error () :bad))) (list #'hash-table-size #'hash-table-test #'hash-table-rehash-size #'hash-table-rehash-threshold))
(mapcar (lambda (args) (handler-case (apply #'make-hash-table args) (type-error () :bad))) '((:rehash-size 0) (:rehash-size 1.0) (:rehash-threshold -1) (:rehash-threshold 1.25)))
(let* ((a #*010) (b (make-array 5 :element-type 'bit :fill-pointer 3 :initial-contents #*01011)) (c (make-array 3 :element-type 'bit :displaced-to #*10101 :displaced-index-offset 1)) (h (make-hash-table :test 'equal))) (setf (gethash a h) :ok) (list (equal a b) (equal a c) (equal a #*011) (equal a #(0 1 0)) (= (sxhash a) (sxhash b) (sxhash c)) (gethash b h) (gethash c h)))
(let ((a (make-symbol "A")) (b (make-symbol "A"))) (list (= (sxhash a) (sxhash b)) (= (sxhash (list a)) (sxhash (list b)))))
