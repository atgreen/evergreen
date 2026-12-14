;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Equal source for both compilers. Ordinary vectors still have tagged elements.
(defun bench-inc (x delta)
  (declare (type fixnum x delta))
  (the fixnum (+ x delta)))
(defun bench-named (n xs)
  (declare (type (integer 0 8388608) n) (type (simple-vector 8192) xs))
  (let ((x 0))
    (declare (type fixnum x))
    (dotimes (i n x)
      (setf x (the fixnum (bench-inc x (the fixnum (aref xs (logand i 8191)))))))))
(defun bench-arithmetic (n xs seed)
  (declare (type (integer 0 8388608) n) (type (simple-vector 8192) xs)
           (type fixnum seed))
  (let ((x seed))
    (declare (type fixnum x))
    (dotimes (i n x)
      (setf x (+ x (the fixnum (aref xs (logand i 8191))))))))
