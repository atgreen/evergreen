;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 runs a closed-over write as one noncollecting helper call. Values in
;; RBX and R12-R14 stay live across it. Closure, double-float and complex
;; construction still use templates. Promote, then compare results.
(progn (defun make-adders (n)
         ;; ACC and I stay live across every closure construction.
         (let ((acc nil))
           (dotimes (i n (mapcar (lambda (f) (funcall f 100)) acc))
             (push (lambda (x) (+ x i)) acc))))
       t)
(progn (defun counter-sum (n)
         ;; COUNT is closed over, so each SETQ writes its cell.
         (let ((count 0) (total 0))
           (flet ((bump (k) (setq count (+ count k))))
             (dotimes (i n (list count total))
               (bump i)
               (setq total (+ total count))))))
       t)
(progn (defun scale-all (v factor)
         (let ((out (make-array (length v))) (s 0d0))
           (dotimes (i (length v) (list out s))
             (let ((x (* (float (svref v i) 1d0) factor)))
               (setf (svref out i) x s (+ s x))))))
       t)
(progn (defun complexes (n)
         ;; Generic + does not accept complex operands yet. Build a list.
         (let ((out nil))
           (dotimes (i n (nreverse out))
             (push (complex (* i 1d0) (- i 0.5d0)) out))))
       t)
(loop repeat 3000 for r = (make-adders 5) finally (return r))
(loop repeat 3000 for r = (counter-sum 10) finally (return r))
(loop repeat 3000 for r = (scale-all #(1 2 3) 0.5d0) finally (return r))
(loop repeat 3000 for r = (complexes 4) finally (return r))
;; Give the compiler worker time to install the T2 bodies.
(sleep 1)
(loop repeat 3000 for r = (make-adders 5) finally (return r))
(loop repeat 3000 for r = (counter-sum 10) finally (return r))
(loop repeat 3000 for r = (scale-all #(1 2 3) 0.5d0) finally (return r))
(loop repeat 3000 for r = (complexes 4) finally (return r))
(make-adders 8)
(counter-sum 100)
(scale-all #(1 2 3 4 5) 1.5d0)
(complexes 10)
(length (make-adders 20000))
(counter-sum 100000)
