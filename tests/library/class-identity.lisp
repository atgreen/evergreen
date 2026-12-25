;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(typep #'(setf class-name) 'standard-generic-function)
(progn (defclass detached () ()) t)
(let* ((original (find-class 'detached)) (instance (make-instance original))) (setf (class-name original) 'detached-original) (let ((new (eval '(defclass detached () ())))) (list (eq original new) (eq (class-of instance) original) (typep instance original) (typep instance new) (class-name original))))
(let* ((original (find-class 'detached)) (instance (make-instance original))) (setf (find-class 'detached) nil) (let ((new (eval '(defclass detached () ())))) (list (eq original new) (typep instance original) (typep instance new))))
(let ((order nil)) (setf (find-class (progn (push 1 order) 'detached) (push 2 order) (progn (push 3 order) nil)) (progn (push 4 order) (find-class 'detached))) (reverse order))
(slot-exists-p #'cons (gensym))
(progn (defstruct (allocate-raw (:constructor nil)) (x (error "unexpected initialization"))) t)
(let ((x (allocate-instance (find-class 'allocate-raw)))) (setf (allocate-raw-x x) 42) (list (allocate-raw-p x) (allocate-raw-x x)))
(progn (defclass name-target-a () ()) t)
(progn (defclass name-target-b () ()) t)
(defun make-by-alias () (class-name (class-of (make-instance 'name-alias))))
(let ((a (find-class 'name-target-a)) (b (find-class 'name-target-b)))
  (setf (find-class 'name-alias) a)
  (list (make-by-alias)
        (progn (setf (find-class 'name-alias) b) (make-by-alias))
        (progn (setf (find-class 'name-alias) nil)
               (handler-case (make-by-alias) (error () :missing)))))
;; Renaming a class leaves the binding alone until DEFCLASS replaces it.
(progn (defclass old-binding () ()) t)
(let ((old (class-of (make-instance 'old-binding)))) (setf (class-name old) 'renamed-binding) (list (eq old (class-of (make-instance 'old-binding))) (progn (eval '(defclass old-binding () ())) (eq old (class-of (make-instance 'old-binding))))))
