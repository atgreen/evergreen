;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; APPLY and MULTIPLE-VALUE-CALL of named functions: every argument count around the register limit, improper and non-list spreads, and long loops.
(defun spread-list (&rest xs) xs)
(defun spread-v0 () (values))
(defun spread-v3 (x) (values x (+ x 1) (+ x 2)))
(defun spread-v6 (x) (values x 1 2 3 4 5))
(list (apply #'spread-list nil) (apply #'spread-list '(1)) (apply #'spread-list 1 '(2 3)) (apply #'spread-list 1 2 3 '(4 5 6)) (apply #'spread-list 1 2 3 '(4 5 6 7)) (apply #'spread-list '(1 2 3 4 5 6 7 8)) (apply #'spread-list 1 2 3 4 5 6 '()) (apply #'spread-list 1 2 3 4 5 6 '(7)))
(list (handler-case (apply #'spread-list 1 '(2 . 3)) (type-error () :improper)) (handler-case (apply #'spread-list 1 5) (type-error () :not-list)))
(list (multiple-value-call #'spread-list (spread-v0)) (multiple-value-call #'spread-list (spread-v3 7)) (multiple-value-call #'spread-list (spread-v6 7)) (multiple-value-call #'spread-list (floor 7 2)) (multiple-value-call #'spread-list 9))
(let ((s 0) (l (list 1 2 3))) (dotimes (i 200000 s) (setq s (+ s (apply #'+ i l) (multiple-value-call #'+ (spread-v3 i))))))
(let ((keep nil)) (dotimes (i 100000) (let ((a (apply #'spread-list i (make-list (mod i 8) :initial-element i))) (b (multiple-value-call #'spread-list (if (evenp i) (spread-v6 i) (spread-v3 i))))) (unless (and (= (length a) (1+ (mod i 8))) (= (length b) (if (evenp i) 6 3))) (return :bad)) (when (zerop (mod i 25000)) (push (list a b) keep)))) keep)
;;; A computed producer uses SAVE-INVOKE. Exercise the register path and
;;; the packet fallback, including a non-tail consumer.
(defun spread-indirect (fn) (multiple-value-call #'spread-list (funcall fn)))
(defun spread-indirect-count (fn) (length (multiple-value-call #'spread-list (funcall fn))))
(loop for n in '(0 1 2 3 4 6 7 12) for xs = (loop for i below n collect i) for fn = (lambda () (values-list xs)) collect (list (spread-indirect fn) (spread-indirect-count fn)))
(let ((calls 0)) (list (spread-indirect (lambda () (incf calls) (values :a :b :c))) calls))
