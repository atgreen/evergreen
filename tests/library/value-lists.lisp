;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; MULTIPLE-VALUE-LIST of a call: zero to six values, fresh mutable lists, closures, APPLY and many cons-block boundaries.
(defun vl-0 () (values))
(defun vl-1 (x) x)
(defun vl-3 (x) (values x (+ x 1) (+ x 2)))
(defun vl-6 (x) (values x 1 2 3 4 5))
(list (multiple-value-list (vl-0)) (multiple-value-list (vl-1 7)) (multiple-value-list (floor 7 2)) (multiple-value-list (vl-3 7)) (multiple-value-list (vl-6 7)))
(list (multiple-value-list (funcall #'vl-3 1)) (multiple-value-list (apply #'vl-3 '(2))) (let ((f (lambda (x) (values x x)))) (multiple-value-list (funcall f 3))))
(let ((a (multiple-value-list (vl-3 1))) (b (multiple-value-list (vl-3 1)))) (setf (car a) :changed) (list a b (eq a b)))
(let ((keep nil)) (dotimes (i 200000) (let ((l (multiple-value-list (vl-3 i)))) (unless (equal l (list i (+ i 1) (+ i 2))) (return :bad)) (when (zerop (mod i 50000)) (push l keep)))) keep)
(let ((s 0)) (dotimes (i 100000 s) (setq s (+ s (length (multiple-value-list (if (evenp i) (vl-6 i) (vl-0))))))))
