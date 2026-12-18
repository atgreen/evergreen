;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

(defun mix-block (out left right n)
  (declare (optimize (speed 3) (safety 1))
           (type (simple-array double-float (*)) out left right)
           (type fixnum n))
  (dotimes (i n out)
    (setf (aref out i) (+ (aref left i) (aref right i)))))

(defun ramp (period)
  (let ((a (make-array 4096 :element-type 'double-float)))
    (dotimes (i 4096 a)
      (setf (aref a i) (- (/ (mod i period) (float period 1d0)) 0.5d0)))))

(defparameter *left* (ramp 256))
(defparameter *right* (ramp 64))
(defparameter *output* (make-array 4096 :element-type 'double-float))

(defun run ()
  (dotimes (k 16384)
    (setf (aref *left* 0) (if (evenp k) 0.25d0 -0.25d0))
    (mix-block *output* *left* *right* 4096)
    (unless (= (aref *output* 0) (if (evenp k) -0.25d0 -0.75d0))
      (error "Stale mix.")))
  (dotimes (i 4096)
    (unless (= (aref *output* i) (+ (aref *left* i) (aref *right* i)))
      (error "Wrong sample."))))
