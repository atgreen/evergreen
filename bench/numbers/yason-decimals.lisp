;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(defpackage :bench-decimals (:use :cl))
(in-package :bench-decimals)
(asdf:load-system :yason)

;; Construct the expected JSON from signed integer cents. Do not ask
;; the floating-point printer to verify its own output.
(defparameter *amounts* (make-array 20000))
(defparameter *expected*
  (with-output-to-string (out)
    (write-char #\[ out)
    (dotimes (i (length *amounts*))
      (let ((cents (- (mod (* 7919 i) 100003) 50001)))
        (setf (aref *amounts* i) (/ cents 100d0))
        (unless (zerop i) (write-char #\, out))
        (when (minusp cents) (write-char #\- out))
        (multiple-value-bind (whole fraction) (truncate (abs cents) 100)
          (format out "~D.~D" whole (truncate fraction 10))
          (unless (zerop (mod fraction 10))
            (write-char (digit-char (mod fraction 10)) out)))))
    (write-char #\] out)))

(defun run-batch ()
  (dotimes (i 3)
    (unless (string= *expected* (with-output-to-string (out) (yason:encode *amounts* out)))
      (error "Incorrect decimal encoding")))
  t)
(when (time (run-batch)) (format t "~&YASON-PASSED~%"))
