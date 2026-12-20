;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Apply floating-point calibration factors to single and double sensor readings.
(in-package :bench-app)

(defparameter *calibrations*
  '((0.25 8.0 2.0) (-0.4 10.0 -4.0) (0.875 16.0 14.0)
    (1.8d0 5.0d0 9.0d0) (0.015625d0 128.0d0 2.0d0) (-0.5d0 20.0d0 -10.0d0)))

(defun check-readings (rows)
  (dolist (row rows)
    (let ((gain (first row)) (reading (second row)) (expected (third row)))
      (unless (and (eql (* gain reading) expected)
                   (eql (* reading gain) expected))
        (error "Incorrect calibration for ~S" row)))))

(defun run ()
  (dotimes (i 16384) (check-readings *calibrations*)))
