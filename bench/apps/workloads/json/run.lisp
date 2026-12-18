;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; CL-JSON: encode a list of records to a JSON string and decode it again.
(in-package :bench-app)

(defun records ()
  (loop for i below 20000
        collect (list (cons :id i)
                      (cons :name (format nil "user-~D" i))
                      (cons :score (/ (mod (* i 37) 1000) 10.0d0))
                      (cons :tags (list "a" "b" (princ-to-string (mod i 13)))))))

(defun run ()
  (let ((total 0))
    (dotimes (round 5)
      (let* ((json (json:encode-json-to-string (records)))
             (back (json:decode-json-from-string json)))
        (incf total (reduce #'+ back :key (lambda (r) (cdr (assoc :id r)))))))
    (unless (= total (* 5 199990000))
      (error "Wrong JSON round trip."))))
