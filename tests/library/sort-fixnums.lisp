;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Compare the complete permutation against an opaque comparison sort.
(defun sort-check (input pred) (let* ((v (copy-seq input)) (ref (sort (copy-seq input) (lambda (x y) (funcall pred x y))))) (and (eq v (sort v pred)) (equalp v ref) (equalp (stable-sort (copy-seq input) pred) ref))))
(defun sort-input (n values) (let ((v (make-array n))) (dotimes (i n v) (setf (svref v i) (svref values (mod (* 17 i) (length values)))))))
(defun sort-both (v) (and (sort-check v #'<) (sort-check v #'>)))
(loop for n in '(0 1 1023 1024 1025 4097) always (sort-both (sort-input n (vector most-negative-fixnum most-positive-fixnum -1 0 1 255 256 -256 -257 65536 -65536))))
(sort-both (make-array 2048 :initial-element -19))
(sort-both (sort-input 2001 #(0 1 255 1 31 19)))
(sort-both (sort-input 2001 #(-65537 -1 -16777217 -257)))
(sort-both (sort-input 2001 #(0 1099511627776 72057594037927936 256 257)))
(let ((v (sort-input 2048 #(1 0 -1)))) (setf (svref v 2047) 1/2) (sort-both v))
(let ((v (sort-input 2048 #(1 0 -1)))) (setf (svref v 2047) (1+ most-positive-fixnum)) (sort-both v))
(let ((v (sort-input 2048 #(1 0 -1))) (calls 0)) (sort v #'< :key (lambda (x) (incf calls) (- x))) (list (plusp calls) (svref v 0) (svref v 2047)))
(let ((v (sort-input 2048 #(1 0 -1))) (calls 0)) (sort v (lambda (a b) (incf calls) (> a b))) (list (plusp calls) (svref v 0) (svref v 2047)))
(let ((v (make-array 2050 :fill-pointer 2048 :initial-element 7))) (setf (aref v 2047) -1 (aref v 2048) -2) (list (eq v (sort v #'<)) (aref v 0) (aref v 2048)))
