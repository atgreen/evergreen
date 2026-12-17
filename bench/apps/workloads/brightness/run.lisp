;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

(defun pixel-sum (pixels)
  (declare (optimize (speed 3) (safety 1))
           (type (simple-array (unsigned-byte 8) (*)) pixels))
  (let ((sum 0))
    (dotimes (i (length pixels) sum)
      (incf sum (aref pixels i)))))

;; A synthetic 2048 x 2048 grayscale image in 64 tiles. Every row
;; contains all 256 intensity levels, with its own horizontal shift.
(defparameter *tiles*
  (let ((tiles (make-array 64)))
    (dotimes (k 64 tiles)
      (let ((tile (make-array 65536 :element-type '(unsigned-byte 8))))
        (dotimes (i 65536)
          (setf (aref tile i) (logand 255 (+ k i (ash i -8)))))
        (setf (aref tiles k) tile)))))

(defun scan-image ()
  (let ((total 0))
    (dotimes (k 64 total)
      (incf total (pixel-sum (aref *tiles* k))))))

(defun run ()
  (dotimes (frame 64)
    (unless (= (scan-image) 534773760)
      (error "Wrong grayscale total."))))
