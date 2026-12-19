;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; &REST lists built inline from argument registers: every count around the register limit, fresh mutable conses, and many cons-block boundaries.
(defun rest-r0 (&rest xs) xs)
(defun rest-r1 (a &rest xs) (cons a xs))
(defun rest-r5 (a b c d e &rest xs) (list a b c d e xs))
(list (rest-r0) (rest-r0 1) (rest-r0 1 2) (rest-r0 1 2 3 4 5 6) (rest-r0 1 2 3 4 5 6 7) (rest-r0 1 2 3 4 5 6 7 8 9))
(list (rest-r1 1) (rest-r1 1 2) (rest-r1 1 2 3 4 5 6) (rest-r1 1 2 3 4 5 6 7))
(list (rest-r5 1 2 3 4 5) (rest-r5 1 2 3 4 5 6) (rest-r5 1 2 3 4 5 6 7))
(let ((a (rest-r0 1 2 3)) (b (rest-r0 1 2 3))) (setf (car a) :changed) (list a b (eq a b) (eq (cdr a) (cdr b))))
(let ((keep nil)) (dotimes (i 200000) (let ((l (rest-r0 i (+ i 1) (+ i 2)))) (unless (equal l (list i (+ i 1) (+ i 2))) (return :bad)) (when (zerop (mod i 50000)) (push l keep)))) keep)
(let ((s 0)) (dotimes (i 100000 s) (setq s (+ s (length (apply #'rest-r1 i (make-list (mod i 7))))))))
