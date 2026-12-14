;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Array functions for the target vector library. The runtime has
;;; rank-one arrays only, so every array is a vector here. Like
;;; vectors.lisp, use TYPEP ranges rather than generic comparisons: the
;;; preview linker loads the number library before this one.

(defun %below (a b)
  (typep (- b a) '(integer 1 4611686018427387903)))

(defun %arrayp (x) (%vectorp x))
(defun %array-rank (array) (%require (%vectorp array)) 1)

(defun %array-dimension (array axis)
  (%require (eq axis 0))
  (array-total-size array))

(defun %array-in-bounds-p (array &rest subscripts)
  (%require (%vectorp array))
  (%require (eq (length subscripts) 1))
  (let ((i (car subscripts)))
    (if (and (typep i '(integer 0 4294967293)) (%below i (array-total-size array))) t nil)))

(defun %array-row-major-index (array &rest subscripts)
  (%require (apply #'%array-in-bounds-p array subscripts))
  (car subscripts))

;;; Bit-array operations. TABLE lists the result bit for the operand
;;; pairs 00, 01, 10 and 11. A RESULT of T reuses BIT-ARRAY-1.
(defun %bit-operation (table a b result)
  (%require (and (bit-vector-p a) (bit-vector-p b) (eq (length a) (length b))))
  (let ((out (cond ((eq result t) a)
                   (result (%require (and (bit-vector-p result) (eq (length result) (length a))))
                           result)
                   (t (make-array (length a) :element-type 'bit)))))
    (dotimes (i (length a))
      (let ((x (aref a i)) (y (aref b i)))
        (setf (aref out i)
              (if (eq x 0)
                  (if (eq y 0) (first table) (second table))
                  (if (eq y 0) (third table) (fourth table))))))
    out))

(defun %bit-and (a b &optional result) (%bit-operation '(0 0 0 1) a b result))
(defun %bit-ior (a b &optional result) (%bit-operation '(0 1 1 1) a b result))
(defun %bit-xor (a b &optional result) (%bit-operation '(0 1 1 0) a b result))
(defun %bit-eqv (a b &optional result) (%bit-operation '(1 0 0 1) a b result))
(defun %bit-nand (a b &optional result) (%bit-operation '(1 1 1 0) a b result))
(defun %bit-nor (a b &optional result) (%bit-operation '(1 0 0 0) a b result))
(defun %bit-andc1 (a b &optional result) (%bit-operation '(0 1 0 0) a b result))
(defun %bit-andc2 (a b &optional result) (%bit-operation '(0 0 1 0) a b result))
(defun %bit-orc1 (a b &optional result) (%bit-operation '(1 1 0 1) a b result))
(defun %bit-orc2 (a b &optional result) (%bit-operation '(1 0 1 1) a b result))
(defun %bit-not (a &optional result) (%bit-operation '(1 1 0 0) a a result))

;;; Adjustable vectors change in place. Other arrays are copied.
(defun %adjust-array (array dimensions &key (element-type nil type-p)
                                          (initial-element nil initial-p)
                                          (initial-contents nil contents-p)
                                          (fill-pointer nil fill-p)
                                          displaced-to (displaced-index-offset 0))
  (unless displaced-to (%require (eq displaced-index-offset 0)))
  (let* ((size (if (consp dimensions)
                   (progn (%require (null (cdr dimensions))) (car dimensions))
                   dimensions))
         (type (if type-p element-type (%array-element-type array)))
         (adjustable (%adjustable-array-p array))
         (fill (cond ((not fill-p) (if (%array-has-fill-pointer-p array)
                                       (let ((f (fill-pointer array))) (if (%below size f) size f))
                                       nil))
                     ((eq fill-pointer t) size)
                     (t fill-pointer))))
    (%require (typep size '(integer 0 4294967293)))
    (when displaced-to
      ;; MAKE-ARRAY's checks apply. An adjustable array takes over the
      ;; new header in place, so existing references see the target.
      (let ((new (%displaced size type displaced-to displaced-index-offset fill adjustable
                             initial-element initial-p initial-contents contents-p)))
        (return-from %adjust-array
          (if adjustable
              (progn
                (setf (%vector-storage array) (%vector-storage new)
                      (%vector-capacity array) size
                      (%vector-offset array) (%vector-offset new)
                      (%vector-fill array) (%vector-fill new))
                array)
              new))))
    (let ((storage (%typed-storage size type initial-element initial-p))
          (old (if (%array-has-fill-pointer-p array) (array-total-size array) (length array))))
      (if contents-p
          (%initialize storage initial-contents)
          (dotimes (i (if (%below old size) old size))
            (setf (aref storage i) (aref array i))))
      (if adjustable
          (progn
            (setf (%vector-storage array) storage (%vector-capacity array) size
                  (%vector-offset array) nil)
            (when fill (setf (%vector-fill array) (%checked-fill size fill)))
            array)
          (%wrap storage fill nil)))))
