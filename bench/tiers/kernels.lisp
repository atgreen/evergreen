;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Portable kernels for comparing T2 with T1 on one architecture
;;; (S390XGOAL.md). Each entry takes a size and returns a checked value.
;;; Inputs are built inside the entry, so both tiers do the same work.

(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))

(defun sum-vector (n)
  ;; Generic arithmetic over a simple vector of fixnums.
  (let ((v (make-array 4096)) (s 0))
    (dotimes (i 4096) (setf (aref v i) i))
    (dotimes (k n s)
      (dotimes (i 4096) (setf s (+ s (aref v i)))))))

(defun list-walk (n)
  ;; CAR, CDR and ENDP over a long list.
  (let ((l (loop for i below 4096 collect i)) (s 0))
    (dotimes (k n s)
      (do ((p l (cdr p))) ((endp p)) (setf s (+ s (car p)))))))

(defun count-chars (n)
  ;; CHAR and CHAR= over a string.
  (let ((str (make-string 4096 :initial-element #\a)) (c 0))
    (setf (char str 100) #\b)
    (dotimes (k n c)
      (dotimes (i 4096) (when (char= (char str i) #\b) (incf c))))))

(defun float-loop (n)
  ;; Declared double-float accumulation.
  (let ((s 0d0))
    (declare (double-float s))
    (dotimes (i n s) (setf s (+ s (* 0.5d0 (float i 1d0)))))))

(defun calls (n)
  ;; Named calls with two arguments.
  (flet ((bump (a b) (logand (+ a b) #xffff)))
    (let ((x 0)) (dotimes (i n x) (setf x (bump x i))))))
