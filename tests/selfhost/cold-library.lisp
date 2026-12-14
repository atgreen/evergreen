;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let* ((tree (list (cons 7 8) 9)) (copy (copy-tree tree))
         (alist (pairlis '(1 2) '(3 4) (acons 5 6 nil))))
    (values (list (equal tree copy) (eq (car tree) (car copy)) (cdr (assoc 2 alist))
                  (cdr (assoc 5 alist)) (make-list 2 :initial-element 7))
            (butlast '(1 2 3 . 4) 1)
            (member-if #'consp '(1 (2) 3))
            (substitute nil 1 '(1 2 1 3) :count 1 :from-end t)
            (substitute '(a 2) 'a '((a 1) (b 3)) :key #'car)
            (reduce #'- '(1 2 3 4) :start 1 :end 4 :from-end t)
            (reduce #'cons #(1 2 3) :initial-value nil :from-end t)
            (reduce #'+ nil)
            (reduce #'+ '((4) (5)) :key #'car)
            (list (char= #\a #\a #\a) (char= #\b #\B)
                  (string= "ABC" "BC" :start1 1) (string= "a" "A"))
            (list (integerp 8) (integerp nil) (minusp -1) (minusp 0)
                  (integer-length -1) (integer-length 0) (integer-length 255)
                  (integer-length -4611686018427387904)
                  (integer-length 4611686018427387903)))))
