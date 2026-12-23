;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((a (make-array nil :element-type 'bit :initial-element 0)))
  (list (bit a) (setf (sbit a) 1) (funcall #'bit a) (setf (bit a) 0) (sbit a)))
(let ((a (make-array '(2 3) :element-type 'bit :initial-element 0)) (i -1))
  (list (setf (bit (progn (incf i) a) (incf i) (incf i)) (progn (incf i) 1))
        i (apply #'sbit a '(1 2)) (setf (sbit a 1 2) 0) (bit a 1 2)))
(let* ((v (make-array 5 :adjustable t :fill-pointer 3 :initial-element 1))
       (w (adjust-array v 4 :fill-pointer nil)))
  (list (length w) (fill-pointer w) (aref w 3)))
(defun array-type-error-p (fn arg)
  (handler-case (progn (funcall fn arg) nil)
    (type-error (c) (and (eq (type-error-datum c) arg)
                         (not (typep arg (type-error-expected-type c)))))))
(list (array-type-error-p #'array-total-size 0)
      (array-type-error-p #'fill-pointer #2a((a)))
      (array-type-error-p #'fill-pointer #(1 2))
      (array-type-error-p #'vector-pop (vector 1)))
