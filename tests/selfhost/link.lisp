;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let ((cycle (list 1 2 3)))
    (setf (cdr (cdr (cdr cycle))) (cdr cycle))
    (values (list (list-length cycle) (list-length nil) (list-length '(1 2 3 4)))
            (intersection '(1 2 3) '(2 4))
            (mapcar #'car (intersection '((2 a) (3 b)) '((3 c)) :key #'car))
            (set-exclusive-or '(1 2 3) '(2 1))
            (set-exclusive-or '(2) '(3) :test (lambda (x y) (= (1+ x) y)))
            (delete-duplicates (list 3 1 2 1) :test #'eq)
            (list (abs -3) (gcd) (gcd -12 18 27) (gcd -4611686018427387904 6))
            (make-sequence 'string 3 :initial-element #\a)
            (make-sequence 'list 2 :initial-element 11)
            (aref (make-sequence 'simple-vector 3 :initial-element 7) 2))))
