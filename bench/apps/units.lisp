;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :bench-app)

;;; Parse integer durations without consuming the first character of the unit.
(defun read-duration (stream)
  (let ((n 0))
    (loop for ch = (read-char stream)
          for digit = (digit-char-p ch)
          while digit do (setf n (+ (* n 10) digit))
          finally (unread-char ch stream))
    (ecase (read-char stream)
      (#\s (* n 1000))
      (#\m (unless (char= #\s (read-char stream)) (error "Expected ms")) n))))

(defparameter *durations*
  (with-output-to-string (output)
    (dotimes (i 1000)
      (write-string "125ms 3s 14ms 75s " output))))

(defun check-durations ()
  (dotimes (pass 100)
    (with-input-from-string (stream *durations*)
      (let ((total 0))
        (dotimes (row 4000)
          (incf total (read-duration stream))
          (unless (char= #\Space (read-char stream)) (error "Missing separator")))
        (unless (and (= total 78139000) (null (read-char stream nil)))
          (error "Invalid duration total"))))))
