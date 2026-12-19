;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Capture the function object before compiling a direct call in result position.
(defparameter *array-reader* #'aref)
(funcall *array-reader* #(10 20) 0)
(progn (defun table-entry (table index) (aref table index)) t)
(list (multiple-value-list (table-entry #(10 20) 1)) (table-entry "abc" 2) (handler-case (table-entry #(1) 1) (type-error () :bounds)))
(list (aref (make-array nil :initial-element 23)) (aref (make-array '(1 2) :initial-element 7) 0 1))

;; Exercise the scalar and bulk paths and both directions of overlapping copies.
(progn (defun octet-range (n) (let ((v (make-array n :element-type '(unsigned-byte 8)))) (dotimes (i n v) (setf (aref v i) (mod i 251))))) t)
(loop for n in '(0 1 7 8 4095 4096 4097 8201) always (loop for offset in '(0 1 19) always (let* ((v (octet-range (+ n offset))) (expected (subseq v 0 n))) (and (eq v (replace v v :start1 offset)) (equalp expected (subseq v offset)) (eq v (replace v v :start2 offset)) (equalp expected (subseq v 0 n)) (loop for i below n always (= (aref v i) (mod i 251)))))))
(let* ((v (octet-range 9300)) (w (subseq v 29 9223))) (setf (aref v 29) 0) (and (= (length w) 9194) (loop for i below (length w) always (= (aref w i) (mod (+ i 29) 251)))))
(let* ((v (octet-range 100)) (w (make-array 53 :element-type '(unsigned-byte 8) :displaced-to v :displaced-index-offset 2 :fill-pointer 38)) (a (make-array 39 :initial-element nil))) (replace a w) (list (length (copy-seq w)) (aref a 0) (aref a 37) (aref a 38)))
