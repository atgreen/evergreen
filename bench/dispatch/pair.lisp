;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

(defgeneric field-count (record column))
(defmethod field-count ((record t) (column t)) 1)
(defmethod field-count ((record vector) (column string)) 2)
(defmethod field-count ((record string) (column character)) 3)

(defun count-records ()
  (let ((record (vector 0 1 2)) (sum 0))
    (dotimes (i 150000)
      (incf sum (field-count record i))
      (when (zerop (logand i 15))
        (incf sum (field-count record "name"))
        (incf sum (field-count "title" #\T))))
    (unless (= sum 196875) (error "Wrong dispatch result"))
    sum))

(time (count-records))
(format t "~&PAIR-PASSED~%")
