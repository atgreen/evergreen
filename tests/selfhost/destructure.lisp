;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun unpack (input)
  (destructuring-bind (&whole all (head . tail) &optional (x head supplied)
                       &rest keys &key (y (+ x 1)) ((:pair (a b)) '(8 9) given)
                       &aux (sum (+ x y)))
      input
    (list (eq all input) head tail x supplied keys y a b given sum)))

(defun check-pattern (input)
  (handler-case (destructuring-bind (a b) input (list a b))
    (error () :rejected)))

(defun main ()
  (let ((hits 0))
    (values (destructuring-bind (x (y . z)) '(1 (2 . 3))
              (declare (ignore y)) (list x z))
            (unpack '((4 . :end)))
            (unpack '((5) 7 :pair (2 3) :y 4 :y 6))
            (check-pattern '(1)) (check-pattern '(1 2 3))
            (destructuring-bind (first &body tail)
                (progn (incf hits) (list :a 1 2))
              (list hits first tail))
            (destructuring-bind (a &key (b a) &allow-other-keys) '(7 :c 8) b))))
