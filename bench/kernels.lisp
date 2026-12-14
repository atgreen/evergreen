;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Mutable inputs are constructed outside the measurement. Both loops must
;; read a different element at each step, including after guarded inlining.
(defun bench-inc (x delta) (+ x delta))
(defun bench-named (n xs)
  (let ((x 0))
    (dotimes (i n x) (setf x (bench-inc x (aref xs (logand i 8191)))))))
(defun bench-arithmetic (n xs seed)
  (let ((x seed))
    (dotimes (i n x) (setf x (+ x (aref xs (logand i 8191)))))))
