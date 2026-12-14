;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; SBCL controls. Keep the same loop bodies and mutable input as kernels.lisp.
(declaim (ftype (function (fixnum fixnum) (values fixnum &optional)) bench-inc))
(defun bench-inc (x delta)
  (declare (type fixnum x delta))
  (the fixnum (+ x delta)))
(defun bench-named (n xs)
  (declare (type (integer 0 8388608) n) (type input-vector xs))
  (let ((x 0))
    (declare (type fixnum x))
    (dotimes (i n x)
      (setf x (bench-inc x (the fixnum (aref xs (logand i 8191))))))))
(defun bench-arithmetic (n xs seed)
  (declare (type (integer 0 8388608) n) (type input-vector xs) (type fixnum seed))
  (let ((x seed))
    (declare (type fixnum x))
    (dotimes (i n x)
      (setf x (+ x (the fixnum (aref xs (logand i 8191))))))))
