;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun inclusive (n)
  (loop for i from 0 to n finally (return i)))

(defun greater (n)
  (do ((i 1 (+ i 2))) ((> i n) i)))

(defun smaller (n)
  (do ((i 20 (- i 2))) ((< i n) i)))

(defun typed (n)
  (declare (type fixnum n))
  (do ((i 0 (1+ i))) ((>= i n) i)
    (declare (type fixnum i))))

(defun interrupted (n)
  (do ((i 0 (1+ i))) ((> i n) i)
    (when (eq i 2) (return-from interrupted i))))

(defun changed (n)
  (do ((i 0 (1+ i))) ((> i n) i)
    (when (eq i 2) (setq i 7))))

(defun empty-range (n)
  (loop for i from 2 to n finally (return i)))

(defun recursive-range (n again)
  (do ((i 0 (1+ i))) ((> i n) i)
    (when (and (eq i 0) again) (recursive-range 1 nil))))

(defun main ()
  (values (inclusive 15) (greater 7.5d0) (smaller 20) (typed 4)
          (interrupted 20) (changed 10) (empty-range 1)
          (let ((sum 0))
            (dotimes (k 512 sum) (incf sum (recursive-range 15 t))))))
