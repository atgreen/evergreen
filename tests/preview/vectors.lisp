;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (let* ((a (make-array 4 :element-type t :initial-element :same))
         (v (vector 0 a 2)))
    (values (simple-vector-p a) (array-total-size a)
            (array-total-size (vector)) (aref a 3)
            (eq a (svref v 1)) (setf (aref v 1) 0)
            (svref v 1) (setf (svref v 2) nil)
            (aref v 2) (aref (make-array 1 :initial-element nil) 0))))

(defun order-test ()
  (let* ((index 0) (a (vector index (setf index 1)))
         (b (make-array index :initial-element (setf index 0)))
         (current a))
    (values (aref a 0) (aref a 1)
            (setf (aref current (progn (setf current b) index))
                  (progn (setf index 1) :new))
            (svref a 0) (svref a 1) (svref b 0))))

(defun bad-index () (setf (aref (vector 1) 1) 2))
(defun negative-index () (setf (svref (vector 1) -1) 2))
(defun bad-length () (make-array -1))
(defun bad-target () (setf (aref "abc" 0) 1))
(defun bad-svref () (svref "abc" 0))

(defun install-child (v)
  (setf (aref v 62) (vector :live))
  nil)

(defun pressure ()
  ;; Each temporary crosses the variable-size allocation budget. The next
  ;; allocation polls, including the two allocations following the store.
  (let ((v (make-array 64)))
    (setf (svref v 0) v)
    (make-array 8192)
    (make-array 8192)
    (install-child v)
    ;; An immediate write on the same card must preserve the young edge.
    (setf (svref v 63) -4294967297)
    (make-array 8192)
    (make-array 8192)
    (make-array 8192)
    (values (eq v (aref v 0)) (svref (svref v 62) 0)
            (array-total-size v) (array-total-size "λ😀") (svref v 63))))

(defun lengths ()
  (let ((items '(a b c)))
    (values (length (make-array 12))
            (length "a😀") (length nil)
            (funcall #'length items) (car items)
            (funcall #'svref (funcall #'vector :x :y) 1))))
