;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;;; Subtract consecutive sensor traces in place, including an odd last sample.
(in-package :bench-app)

(defun difference! (samples previous n)
  (dotimes (i n samples)
    (decf (aref samples i) (aref previous i))))

(defparameter *previous* (make-array 4097 :element-type 'double-float :initial-element 0.25d0))
(defparameter *samples* (make-array 4097 :element-type 'double-float :initial-element 0d0))

(defun run ()
  (fill *samples* 4096d0)
  (dotimes (k 4096)
    (setf (aref *previous* 0) (if (evenp k) 0.25d0 0.75d0))
    (difference! *samples* *previous* 4097))
  (dotimes (i 4097)
    (unless (= (aref *samples* i) (if (zerop i) 2048d0 3072d0))
      (error "Incorrect difference at sample ~D" i))))
