;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

(defvar *outputs* (make-array 4096))
(defvar *texts* (make-array 4096))

(defun start-streams ()
  (dotimes (i (length *outputs*))
    (setf (aref *outputs* i) (make-string-output-stream))))

(defun append-chars (width)
  (dotimes (i (length *outputs*))
    (let ((s (aref *outputs* i)))
      (dotimes (j width) (write-char #\x s)))))

(defun drain-streams ()
  (dotimes (i (length *outputs*))
    (setf (aref *texts* i) (get-output-stream-string (aref *outputs* i)))))

(defun check-texts (width)
  (let ((expected (make-string width :initial-element #\x)))
    (dotimes (i (length *texts*))
      (unless (string= expected (aref *texts* i)) (error "Bad text")))))
(start-streams)
(dotimes (r 3) (append-chars 256) (drain-streams) (check-texts 256))

(defun pause-step ()
  (format t "~%STEP-DONE~%")
  (finish-output)
  (unless (eq :go (read)) (error "Bad step")))

(defun measure-streams ()
  (pause-step)
  (append-chars 0)
  (pause-step)
  (append-chars 256)
  (pause-step)
  (drain-streams)
  (pause-step)
  (check-texts 256)
  (format t "~%TEXTS-PASSED~%")
  (format t "~%STEP-DONE~%")
  (finish-output))
(measure-streams)
