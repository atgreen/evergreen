;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun first-place (x) (car x))
(let ((reader 'car)) (defsetf first-place (x) (v) `(setf (,reader ,x) ,v)))
(let ((x (list 1))) (list (setf (first-place x) 2) x))
(let ((reader 'cdr)) (define-setf-expander rest-place (x &environment env) (get-setf-expansion (list reader x) env)))
(let ((x (list 1))) (list (setf (rest-place x) 2) x))
(let ((fn (gensym))) (multiple-value-bind (temps forms stores writer reader) (get-setf-expansion (list fn 'x)) (list (length temps) forms (length stores) (equal (second writer) `(function (setf ,fn))) (equal reader (cons fn temps)))))
