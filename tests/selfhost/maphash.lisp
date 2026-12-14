;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defmacro folded-sum ()
  (let ((table (make-hash-table)) (sum 0))
    (setf (gethash 2 table) 3 (gethash 4 table) 5)
    (maphash (lambda (k v) (setf sum (+ sum (+ k v)))) table)
    sum))

(defun main ()
  (let ((h (make-hash-table :test 'eq)) (sum 0) (seen 0))
    (dotimes (i 32) (setf (gethash (list i) h) i))
    (let ((result
            (maphash (lambda (k v)
                       (setf seen (1+ seen) sum (+ sum v))
                       (make-array 2048)
                       (if (oddp (car k)) (remhash k h)
                           (setf (gethash k h) (1+ v))))
                     h)))
      (let ((after 0))
        (maphash (lambda (k v) (setf after (+ after (+ (car k) v)))) h)
        (values (folded-sum) result sum seen (hash-table-count h) after)))))
