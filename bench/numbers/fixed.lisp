;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

;; Use the same scores as the CL-JSON round trip, with integer arithmetic
;; for the independent expected text. Keep construction outside the timer.
(defparameter *scores* (make-array 1000))
(defparameter *score-text* (make-array 1000))
(dotimes (i 1000)
  (let ((n (mod (* i 37) 1000)))
    (setf (aref *scores* i) (/ n 10d0)
          (aref *score-text* i) (format nil "~D.~D" (truncate n 10) (mod n 10)))))

(defun check-scores (rounds)
  (let ((stream (make-string-output-stream)))
    (dotimes (j rounds)
      (dotimes (i 1000)
        (format stream "~F" (aref *scores* i))
        (unless (string= (get-output-stream-string stream) (aref *score-text* i))
          (error "Incorrect score at index ~D" i)))))
  t)

(check-scores 1)
(when (time (check-scores 100)) (write-line "SCORES-PASSED"))
