;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 stores through SVREF inline, with the write barrier and no
;; spill of other live values. Loop enough for automatic promotion,
;; then check the results and every failure.
(progn (defun fill-squares (v n) (dotimes (i n v) (setf (svref v i) (* i i)))) t)
(loop repeat 3000 for v = (fill-squares (make-array 12) 12) finally (return v))
(progn (defun cons-cells (v n) (dotimes (i n v) (setf (svref v i) (list i (svref v (- n i 1)))))) t)
(loop repeat 2000 for v = (cons-cells (make-array 6 :initial-element :x) 6) finally (return v))
(progn (defun store-at (v i x) (setf (svref v i) x)) t)
(loop repeat 3000 for r = (store-at (make-array 3) 2 :ok) finally (return r))
(handler-case (store-at (make-array 3) 3 :bad) (error () :bounds))
(handler-case (store-at (make-array 3) -1 :bad) (error () :bounds))
(handler-case (store-at (make-array 3) :x :bad) (error () :index))
(handler-case (store-at "abc" 0 #\z) (error () :type))
(handler-case (store-at (make-array 3 :fill-pointer 1) 0 1) (error () :type))
(handler-case (store-at nil 0 1) (error () :type))
(let ((v (make-array 4 :initial-element 0))) (store-at v 1 (make-string 2 :initial-element #\q)) v)
