;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun i16-check (v) (list (array-element-type v) (typep v '(vector (signed-byte 16))) (typep v '(vector (unsigned-byte 16))) (typep v '(simple-array (signed-byte 16) (*))) (length v) (coerce v 'list)))
(i16-check (make-array 0 :element-type '(signed-byte 16)))
(let ((v (make-array 9 :element-type '(signed-byte 16) :initial-element -1234))) (setf (aref v 0) -32768 (aref v 1) -1 (aref v 7) 0 (aref v 8) 32767) (list (i16-check v) (i16-check (copy-seq v)) (i16-check (subseq v 6))))
(defun sample-buffer (k) (make-array 4 :element-type k :initial-contents '(-1234 -1 0 1234)))
(mapcar (lambda (k) (let ((v (sample-buffer k))) (list (upgraded-array-element-type k) (i16-check v)))) '((signed-byte 16) (signed-byte 13) (integer -3000 3000)))
(defun sample-store (v x) (handler-case (setf (aref v 1) x) (type-error () :bad)))
(let ((v (sample-buffer '(signed-byte 16)))) (list (mapcar (lambda (x) (sample-store v x)) '(-32768 32767 -32769 32768 :bad 1/3)) (i16-check v)))
(let* ((v (sample-buffer '(signed-byte 16))) (w (make-array 2 :element-type '(signed-byte 16) :displaced-to v :displaced-index-offset 1))) (setf (aref w 1) -23456) (list (i16-check w) (i16-check v)))
(let ((v (make-array 2 :element-type '(signed-byte 16) :initial-element -1 :fill-pointer 2 :adjustable t))) (vector-push-extend -32768 v) (i16-check v))
(let ((v (make-array '(2 3) :element-type '(signed-byte 16) :initial-element -32768))) (setf (aref v 1 1) 32767) (list (array-element-type v) (aref v 0 2) (row-major-aref v 4)))
(i16-check (coerce '(-2 3777) '(simple-array (signed-byte 16) (*))))
(i16-check (map '(vector (signed-byte 16)) #'1+ '(-32768 -1 32766)))
(defun coerce-samples (seq spec) (coerce seq spec))
(let ((v (make-array 4 :element-type '(signed-byte 16) :initial-element -4096 :fill-pointer 2))) (i16-check (coerce-samples v '(simple-array (signed-byte 16) (*)))))
