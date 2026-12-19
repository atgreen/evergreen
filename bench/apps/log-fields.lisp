;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Load after workloads/ppcre/run.lisp. Keep formatting and scanner
;;; construction outside the timed requests.
(in-package :bench-app)
(defparameter *access-lines* (map 'vector #'log-line (loop for i below 1000 collect i)))
(defparameter *response-fields* (cl-ppcre:create-scanner " ([0-9]{3}) ([0-9]+)$"))

(defun check-response-fields ()
  (let ((status-sum 0) (byte-sum 0))
    (dotimes (pass 100)
      (dotimes (i (length *access-lines*))
        (let ((line (aref *access-lines* i)))
          (multiple-value-bind (start end starts ends) (cl-ppcre:scan *response-fields* line)
            (declare (ignore end))
            (unless start (error "Invalid access log line"))
            (incf status-sum (parse-integer line :start (aref starts 0) :end (aref ends 0)))
            (incf byte-sum (parse-integer line :start (aref starts 1) :end (aref ends 1)))))))
    (unless (and (= status-sum 32160000) (= byte-sum 649350000))
      (error "Invalid totals ~S ~S" status-sum byte-sum))
    (values status-sum byte-sum)))
