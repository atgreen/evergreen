;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; SORT of a large simple vector with a generic predicate, then a scan.
(in-package :bench-app)

(defun pseudo-random-vector (n)
  (let ((v (make-array n)) (s 12345))
    (dotimes (i n v)
      (setf s (mod (+ (* s 1103515245) 12345) 2147483648))
      (setf (aref v i) s))))

(defun run ()
  (let ((v (sort (pseudo-random-vector 1000000) #'<)))
    (dotimes (i (1- (length v)))
      (when (> (aref v i) (aref v (1+ i)))
        (error "Vector is not sorted.")))
    (unless (and (= (aref v 0) 1631) (= (aref v 999999) 2147483573))
      (error "Wrong sorted extremes."))))
