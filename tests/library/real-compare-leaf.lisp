;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; T2 compares fixnums inline and sends other reals to an out-of-line
;; helper that preserves live registers. Loop enough for automatic
;; promotion, then mix every real type into the promoted loops.
(progn (defun count-below (v n limit)
         (let ((c 0)) (dotimes (i n c) (when (< (svref v i) limit) (incf c))))) t)
(defparameter *reals* (let ((v (make-array 64))) (dotimes (i 64 v) (setf (svref v i) i))))
(loop repeat 3000 for c = (count-below *reals* 64 32) finally (return c))
(progn (setf (svref *reals* 3) 2.5 (svref *reals* 40) (expt 2 80) (svref *reals* 5) -1/3
             (svref *reals* 50) 31.5d0 (svref *reals* 7) (- (expt 2 70)))
       (list (count-below *reals* 64 32) (count-below *reals* 64 31.75)
             (count-below *reals* 64 (expt 2 81)) (count-below *reals* 64 -1/2)))
;; Values live across the comparison survive the helper.
(progn (defun sum-above (v n limit)
         (let ((s 0) (k 0))
           (dotimes (i n (list s k))
             (let ((x (svref v i)))
               (when (>= x limit) (setf s (+ s i) k (+ k 1))))))) t)
(loop repeat 3000 for r = (sum-above *reals* 64 30) finally (return r))
(list (sum-above *reals* 64 30) (sum-above *reals* 64 1/3) (sum-above *reals* 64 (expt 2 79)))
(progn (defun order (a b) (cond ((< a b) :lt) ((> a b) :gt) (t :eq))) t)
(loop repeat 3000 for r = (order 3 4) finally (return r))
(list (order 1 2) (order 2 1) (order 2 2) (order (expt 2 70) 3) (order 3 (expt 2 70))
      (order 1/2 1) (order 1.5 1) (order -1 0.5d0) (order 1/2 0.5) (order (- (expt 2 64)) -1))
(handler-case (count-below (vector 1 :y) 2 5) (type-error () :type-error))
(handler-case (order 1 #c(1 2)) (type-error () :type-error))
(handler-case (order nil 1) (type-error () :type-error))
