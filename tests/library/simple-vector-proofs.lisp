;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 reads and writes vectors from (MAKE-ARRAY N) through SVREF. Loop
;; enough for automatic promotion, then compare with SBCL.
;; Two fresh buffers swapped through a loop phi.
(progn (defun swap-sum (n) (let ((a (make-array n :initial-element 1)) (b (make-array n :initial-element 0)) (sum 0)) (dotimes (pass 4) (dotimes (i n) (setf (aref b i) (+ (aref a i) pass))) (let ((tmp a)) (setf a b) (setf b tmp))) (dotimes (i n sum) (incf sum (aref a i))))) t)
(loop repeat 3000 for s = (swap-sum 17) finally (return s))
;; A fresh vector mixed with an argument must keep generic access.
(progn (defun mixed-first (v flag) (let ((w (if flag (make-array 3 :initial-element :fresh) v))) (setf (aref w 0) (aref w 1)) (aref w 0))) t)
(loop repeat 3000 for r = (list (mixed-first "xyz" nil) (mixed-first (make-array 3 :element-type 'bit :initial-element 1) nil) (mixed-first nil t)) finally (return r))
;; Fill pointers, adjustable arrays and initial contents are not proven.
(progn (defun fill-pointer-last (n) (let ((v (make-array n :fill-pointer 2 :initial-element 5))) (setf (aref v (1- n)) 9) (list (length v) (aref v (1- n))))) t)
(loop repeat 3000 for r = (fill-pointer-last 6) finally (return r))
(progn (defun contents-sum (n) (let ((v (make-array n :initial-contents (loop for i below n collect i))) (s 0)) (dotimes (i n s) (incf s (aref v i))))) t)
(loop repeat 3000 for r = (contents-sum 9) finally (return r))
;; Bad indexes still signal after promotion.
(progn (defun fresh-ref (n i) (let ((v (make-array n :initial-element 0))) (aref v i))) t)
(loop repeat 3000 for r = (fresh-ref 4 3) finally (return r))
(handler-case (fresh-ref 4 4) (error () :bounds))
(handler-case (fresh-ref 4 -1) (error () :bounds))
(handler-case (fresh-ref 4 :x) (error () :bounds))
(progn (defun fresh-set (n i) (let ((v (make-array n :initial-element 0))) (setf (aref v i) 7) v)) t)
(loop repeat 3000 for r = (fresh-set 3 2) finally (return r))
(handler-case (fresh-set 3 3) (error () :bounds))
