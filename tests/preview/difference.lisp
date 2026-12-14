;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :filter-a (:use))
(defpackage :filter-b (:use))
(in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun reconcile ()
    (let* ((a (find-package :filter-a)) (b (find-package :filter-b))
           (aliases (list "A" "OLD" "B")) (names (list "A" "B"))
           (xs (list '(1 :a) '(2 :b) '(3 :c)))
           (packages (list a b)))
      (list (remove-if (lambda (x) (member x names :test 'equal)) aliases)
            aliases
            (remove-if-not (lambda (x) (eq x 2)) xs :key 'car)
            (remove-if (lambda (c) (eq c #\a)) "aaλaa" :start 1 :end 4 :count 1 :from-end t)
            (eq b (first (set-difference packages (list a))))
            (set-difference xs '((1) (3)) :key #'car)
            (set-difference '(1 2 3) '(2 3) :test (lambda (x y) (eq (+ x 1) y)))
            (set-difference xs '((1) (2)) :key 'car :test-not (lambda (x y) (not (eq x y))))
            (set-difference aliases names :test 'equal)
            (set-difference nil packages)
            (eq a (first packages))))))

(defmacro host-reconcile () (list 'quote (reconcile)))
(defun main ()
  (values (host-reconcile) (reconcile)
          (funcall 'remove-if #'null '(nil 1 nil 2))
          (coerce (remove-if-not #'identity (vector nil 2 3)) 'list)))
