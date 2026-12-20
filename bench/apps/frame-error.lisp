;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

(defun square (sample) (* sample sample))
(defun frame-error (signal reference)
  (let ((total 0))
    (dotimes (i (length signal) total)
      (incf total (square (- (aref signal i) (aref reference i)))))))

(defun samples (rate)
  (let ((v (make-array 32768 :element-type '(unsigned-byte 8))))
    (dotimes (i (length v) v)
      (setf (aref v i) (mod (* i rate) 256)))))

(defparameter *signal* (samples 37))
(defparameter *reference* (samples 39))
;; 128 repetitions of the exact error for one period of 256 pixels.
(defun run ()
  (dotimes (frame 64)
    (unless (= (frame-error *signal* *reference*) 354877440)
      (error "Wrong squared error"))))
