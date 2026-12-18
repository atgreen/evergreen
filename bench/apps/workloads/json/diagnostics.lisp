;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Load after the standard JSON workload. Keep these probes out of RUN.
(in-package :bench-app)

(defmacro measure (phase form)
  `(progn
     (format *trace-output* "~&~A~%" ,phase)
     (finish-output *trace-output*)
     (time ,form)))

(defun measure-rounds ()
  (let ((total 0))
    (dotimes (round 5)
      (format *trace-output* "~&Round ~D~%" (1+ round))
      (let* ((data (measure "Build records" (records)))
             (text (measure "Encode" (json:encode-json-to-string data)))
             (back (measure "Decode" (json:decode-json-from-string text))))
        (incf total (measure "Check IDs"
                      (reduce #'+ back :key (lambda (r) (cdr (assoc :id r))))))))
    (unless (= total (* 5 199990000)) (error "Wrong JSON round trip."))))

(defun encode-rows (data encoder)
  (with-output-to-string (out)
    (json:with-array (out)
      (dolist (row data)
        (json:as-array-member (out) (funcall encoder row out))))))

(defun compare-encoders ()
  ;; Hold the outer loop fixed while changing how each row is encoded.
  (let* ((data (records))
         (normal (measure "Original" (json:encode-json-to-string data)))
         (generic (measure "Generic rows" (encode-rows data #'json:encode-json)))
         (direct (measure "Known alist rows" (encode-rows data #'json:encode-json-alist))))
    (unless (and (string= normal generic) (string= normal direct))
      (error "Encoder output differs."))
    (format t "~&All three encoders produced the same ~D characters.~%" (length normal))))

(defun diagnose-json ()
  (measure-rounds)
  (compare-encoders)
  (write-line "JSON-DIAGNOSTICS-PASSED"))
