;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defun reduce-doubles (a)
  (declare (type (simple-array double-float (*)) a)
           (optimize (speed 3) (safety 1)))
  (let ((s 0d0))
    (declare (type double-float s))
    (dotimes (i (length a) s) (incf s (aref a i)))))
(defparameter *data* (make-array 513 :element-type 'double-float :initial-element 1.5d0))
(defun check-reduction ()
  (dotimes (i 4096)
    (unless (= (reduce-doubles *data*) 769.5d0) (error "Wrong sum"))))
(time (check-reduction))
(sleep 0.3)
(time (check-reduction))
(write-line "REDUCTION-PASSED")
