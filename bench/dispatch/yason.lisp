;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :bench-yason (:use :cl))
(in-package :bench-yason)

(asdf:load-system :yason)

;;; Construct input and an independent reference string before timing.
(defparameter *rows* (make-array 20000))
(dotimes (i (length *rows*))
  (setf (aref *rows* i) (vector i (if (oddp i) "open" "closed") (mod i 256))))
(defparameter *expected*
  (with-output-to-string (out)
    (write-char #\[ out)
    (dotimes (i (length *rows*))
      (unless (zerop i) (write-char #\, out))
      (format out "[~D,\"~A\",~D]" i (if (oddp i) "open" "closed") (mod i 256)))
    (write-char #\] out)))
(defun run-batch ()
  (dotimes (i 3)
    (unless (string= *expected* (with-output-to-string (s) (yason:encode *rows* s)))
      (error "Incorrect output")))
  (length *expected*))
(if (= (time (run-batch)) 380269)
    (format t "~&YASON-PASSED~%")
    (error "Wrong encoded length"))
