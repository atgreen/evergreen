;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 reads a special variable through the inline global cache probe.
;; A dynamically bound or unbound variable takes a cold control call that
;; saves and restores the live registers. Loop enough for promotion, then
;; read the same variables global, rebound and unbound.
(defvar *scale* 3)
(defvar *offset* 10)
(defvar *later*)
(progn (defun scaled-sum (v n)
         ;; S, I and V stay live in registers across every read.
         (let ((s 0))
           (dotimes (i n s)
             (setf s (+ s (* (svref v i) *scale*) *offset*))))) t)
(progn (defun read-later () (list :before *later* :after)) t)
(defparameter *numbers* (let ((v (make-array 16))) (dotimes (i 16 v) (setf (svref v i) i))))
(loop repeat 3000 for r = (scaled-sum *numbers* 16) finally (return r))
;; Give the compiler worker time to install the T2 bodies.
(sleep 1)
(loop repeat 3000 for r = (scaled-sum *numbers* 16) finally (return r))
(scaled-sum *numbers* 16)
(let ((*scale* 5)) (scaled-sum *numbers* 16))
(let ((*scale* 2) (*offset* -1)) (list (scaled-sum *numbers* 16) *scale* *offset*))
(list *scale* *offset*)
(progn (setf *scale* 7) (prog1 (scaled-sum *numbers* 16) (setf *scale* 3)))
(handler-case (read-later) (unbound-variable (c) (list :unbound (cell-error-name c))))
(loop repeat 3000 do (handler-case (read-later) (unbound-variable () nil)))
(let ((*later* 42)) (read-later))
(handler-case (read-later) (unbound-variable (c) (list :unbound (cell-error-name c))))
;; Promote while the read is skipped, then read the unbound variable in T2.
(progn (defun maybe-later (flag x) (if flag (list x *later* x) (+ x 1))) t)
(loop repeat 3000 for r = (maybe-later nil 1) finally (return r))
(sleep 1)
(loop repeat 3000 for r = (maybe-later nil 1) finally (return r))
(handler-case (maybe-later t 5) (unbound-variable (c) (list :unbound (cell-error-name c))))
(let ((*later* :bound)) (maybe-later t 6))
