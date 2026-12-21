;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 allocates conses inline with register operands. Only an exhausted
;; cons area polls, from a cold path that saves and reloads the live
;; registers around the collection. Loop enough for automatic promotion,
;; then allocate enough to collect many times inside the promoted loops.
(progn (defun interleave (n)
         (let (l) (dotimes (i n l) (setf l (cons i (cons (- i) l)))))) t)
(progn (defun zip-pairs (a b)
         (let (out) (loop for x in a for y in b do (push (cons x y) out)) (nreverse out))) t)
(progn (defun keep-live (n)
         ;; X, Y and the counters stay in registers across every allocation.
         (let ((x (list :x)) (y (vector 1 2)) (sum 0) (cells nil))
           (dotimes (i n (list (car x) (svref y 1) sum (length cells) (car cells)))
             (push (cons i x) cells)
             (incf sum i)))) t)
(loop repeat 3000 for r = (interleave 20) finally (return (length r)))
(loop repeat 3000 for r = (zip-pairs '(1 2 3) '(a b c)) finally (return r))
(loop repeat 3000 for r = (keep-live 10) finally (return r))
;; Give the compiler worker time to install the T2 bodies.
(sleep 1)
(loop repeat 2000 for r = (keep-live 10) finally (return r))
(let ((l (interleave 400000))) (list (length l) (subseq l 0 6) (car (last l))))
(let ((z (zip-pairs (loop for i below 300000 collect i) (loop for i below 300000 collect (* 2 i)))))
  (list (length z) (first z) (car (last z)) (reduce #'+ z :key #'cdr)))
(keep-live 500000)
