;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; A successful check reads once. Each correction writes and reads again.
(let ((calls 0) (cell (list 42))) (list (check-type (car (progn (incf calls) cell)) integer) calls))
(let ((calls 0) (cell (list :bad))) (symbol-macrolet ((slot (car (progn (incf calls) cell)))) (handler-bind ((type-error (lambda (e) (store-value 42 e)))) (check-type slot integer))) (list calls cell))
(defun normalized-slot (x) (car x))
(progn (define-setf-expander normalized-slot (arg) (let ((tmp (gensym)) (new (gensym))) (values (list tmp) (list arg) (list new) `(setf (car ,tmp) (if (eq ,new :good) 7 ,new)) `(car ,tmp)))) nil)
(let ((calls 0) (errors 0) (cell (list :bad))) (handler-bind ((type-error (lambda (e) (incf errors) (store-value (case errors (1 :again) (2 :good) (t 10)) e)))) (check-type (normalized-slot (progn (incf calls) cell)) integer)) (list calls errors cell))
