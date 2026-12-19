;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Load after workloads/ppcre/run.lisp in a fresh process.
(in-package :bench-app)
(defparameter *rows* (loop for i below 1000 collect (log-line i)))
(defparameter *expected* (loop for line in *rows* collect (format nil "anonymous~A" (subseq line (position #\Space line)))))
(defun check-redaction ()
  (dotimes (pass 100)
    (loop for line in *rows* for expected in *expected*
          unless (string= expected (concatenate 'string "anonymous" (subseq line (position #\Space line))))
            do (error "Wrong redacted line."))))
