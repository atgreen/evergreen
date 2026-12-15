;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

#+egcl
(defun bad-store () (setf (aref (make-array 1 :element-type 'bit) 0) 2))
#+egcl
(defun bad-index () (bit (make-array 65 :element-type 'bit) 65))
#+egcl
(defun bad-sbit () (sbit (make-array 1 :element-type 'bit :fill-pointer 1) 0))
#+egcl
(defun bad-fill () (make-array 1 :element-type 'bit :initial-element -1))
#+egcl
(defun bad-bit () (bit (vector 1) 0))

(defun main ()
  (let* ((v (make-array 129 :element-type 'bit :initial-element 1))
         (w (make-array 2 :element-type '(unsigned-byte 1) :initial-contents '(1 0)
                          :adjustable t :fill-pointer 1))
         (literal #129*0101)
         (shared #(#1=#*101 #1# #*))
         (kind 'simple-bit-vector))
    (setf (bit v 0) 0 (sbit v 63) 0 (aref v 64) 0 (sbit v 128) 0)
    (let ((c (copy-seq v)))
      (setf (sbit v 64) 1)
      (dotimes (i 4) (make-array 8192))
      (values (list (length literal) (bit literal 0) (bit literal 1)
                    (bit literal 63) (bit literal 64) (bit literal 128)
                    (eq (aref shared 0) (aref shared 1))
                    (sbit (aref shared 0) 2) (length (aref shared 2)))
              (list (typep w '(bit-vector 2)) (typep w 'simple-bit-vector)
                    (bit-vector-p w) (length w) (array-total-size w)
                    (typep v '(vector bit 129)) (simple-vector-p v)
                    (simple-bit-vector-p (make-array 0 :element-type 'bit)))
              (list (simple-bit-vector-p c) (length c) (bit c 0) (bit c 62)
                    (sbit c 63) (aref c 64) (bit v 64) (bit c 65) (bit c 127) (bit c 128))
              (list (vector-push-extend 1 w) (vector-push-extend 0 w)
                    (bit-vector-p w) (bit w 2) (simple-bit-vector-p (copy-seq w)))
              (coerce (reverse (subseq c 62 66)) 'list)
              (simple-bit-vector-p (coerce w kind))
              (bit-vector-p (map 'bit-vector #'identity w))
              (simple-vector-p (coerce v '(vector t)))
              (coerce (concatenate 'simple-bit-vector w '(1 0)) 'list)))))
