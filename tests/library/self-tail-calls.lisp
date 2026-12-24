;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A function that calls itself in tail position runs in constant stack.
(defun stc-count (n) (if (zerop n) 42 (stc-count (1- n))))
(stc-count 10000000)
(defun stc-sum (n acc) (cond ((zerop n) acc) (t (stc-sum (1- n) (+ acc 1)))))
(stc-sum 10000000 0)
(defun stc-when (n) (when (plusp n) (stc-when (1- n))))
(stc-when 10000000)
(defun stc-typed (n) "Count down." (declare (type fixnum n)) (if (zerop n) :done (stc-typed (1- n))))
(stc-typed 10000000)
(defun stc-early (n) (if (zerop n) (return-from stc-early :early) (stc-early (1- n))))
(stc-early 5)
(defun stc-swap (a b n) (if (zerop n) (list a b) (stc-swap b a (1- n))))
(list (stc-swap 1 2 3) (stc-swap 1 2 4))
(defun stc-length (l acc) (if (endp l) acc (stc-length (cdr l) (1+ acc))))
(stc-length (make-list 1000000) 0)
(defun stc-fact (n) (if (< n 2) 1 (* n (stc-fact (1- n)))))
(stc-fact 20)
(defun stc-closures (n acc) (if (zerop n) (mapcar #'funcall acc) (stc-closures (1- n) (cons (let ((k n)) (lambda () k)) acc))))
(stc-closures 3 nil)
;; The built-in numeric equality compiler macro must not prevent a LABELS loop.
(labels ((f (n acc) (if (= n 0) acc (f (1- n) (1+ acc))))) (f 10000000 0))
(labels ((f (n) (if (/= n 0) (f (1- n)) :done))) (f 10000000))
