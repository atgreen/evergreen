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
