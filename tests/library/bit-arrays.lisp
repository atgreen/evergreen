;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Scalars, empty dimensions and matrices retain their shape.
(let* ((a (make-array nil :element-type 'bit :initial-element 1))
       (b (bit-not a)))
  (list (array-dimensions b) (array-element-type b) (aref b) (aref a)))
(array-dimensions (bit-not (make-array '(3 0 2) :element-type 'bit)))
(let* ((a (make-array '(2 2) :element-type 'bit :initial-contents '((0 1) (1 1))))
       (b (bit-not a))
       (out (make-array '(2 2) :element-type 'bit :initial-element 0)))
  (list (eq out (bit-xor a b out)) (eq a (bit-and a b t)) a b out))
;; A displaced destination updates the underlying vector.
(let* ((bits (copy-seq #*100001))
       (out (make-array '(2 2) :element-type 'bit :displaced-to bits :displaced-index-offset 1)))
  (bit-not out t)
  bits)
;; A fill pointer limits sequence length, but bit operations use all cells.
(let* ((a (make-array 4 :element-type 'bit :initial-contents '(1 0 1 0) :fill-pointer 1))
       (b (bit-xor a #*1100)))
  (list (fill-pointer a) b))
;; Equal element counts alone do not make the dimensions compatible.
(let ((a (make-array '(2 2) :element-type 'bit :initial-element 0))
      (b (make-array '(1 4) :element-type 'bit :initial-element 1)))
  (list (handler-case (bit-not a b) (error () :shape))
        (handler-case (bit-xor a b) (error () :shape))
        b))
;; The vector path and the displaced fallback both evaluate each input once.
(defun bit-place-order (a) (let ((i 0) (events nil)) (list (setf (bit (progn (push :array events) a) (progn (push :index events) i)) (progn (push :value events) (incf i))) (funcall #'bit a 0) (bit a 1) (reverse events))))
(bit-place-order (make-array 2 :element-type 'bit :initial-element 0))
(bit-place-order (make-array 2 :element-type 'bit :displaced-to (copy-seq #*000) :displaced-index-offset 1))
(defun sbit-place-order (a) (let ((i 0)) (list (setf (sbit a i) (incf i)) (sbit a 0) (sbit a i))))
(sbit-place-order (make-array 2 :element-type 'bit :initial-element 0))
(let ((a (make-array nil :element-type 'bit :initial-element 0))) (list (setf (sbit a) 1) (bit a)))
(let ((a (make-array '(2 3) :element-type 'bit :initial-element 0))) (list (setf (bit a 1 2) 1) (sbit a 1 2)))
