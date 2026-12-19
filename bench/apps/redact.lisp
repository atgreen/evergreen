;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Load after workloads/ppcre/run.lisp. Drop client addresses from
;;; access logs and preserve the rest of every line, including quotes.
(in-package :bench-app)
(defparameter *log-source*
  (with-output-to-string (out)
    (dotimes (i 1000) (write-line (log-line i) out))))
(defparameter *log-expected*
  (with-output-to-string (out)
    (dotimes (i 1000)
      (let ((line (log-line i)))
        (write-line line out :start (1+ (position #\Space line)))))))
(defun redact-log (source)
  (with-input-from-string (in source)
    (with-output-to-string (out)
      (loop while (peek-char nil in nil nil) do
        (loop until (char= #\Space (read-char in)))
        (loop for ch = (read-char in) do (write-char ch out)
              until (char= ch #\Newline))))))
(defun check-redaction ()
  (dotimes (pass 100)
    (unless (string= *log-expected* (redact-log *log-source*))
      (error "Wrong redacted log."))))
