;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

(defgeneric storage-size (object))
(defmethod storage-size ((object t)) 0)
(defmethod storage-size ((object vector)) (length object))
(defmethod storage-size ((object string)) (* 2 (length object)))
(defmethod storage-size ((object stream)) 1)
(defmethod storage-size ((object string-stream)) 2)

(defun storage-batch (count)
  (let ((stream (make-string-input-stream "payload"))
        (data (vector 1 2 3 4 5))
        (sum 0))
    (dotimes (i count)
      (incf sum (storage-size stream))
      (incf sum (storage-size data))
      (incf sum (storage-size "file")))
    (unless (= sum (* count 15)) (error "Incorrect storage total"))
    sum))

(time (storage-batch 100000))
(format t "~&STORAGE-PASSED~%")
