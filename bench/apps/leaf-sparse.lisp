;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Keep one in every 256 promoted strings. Check resident memory in
;;; fresh processes after 0, 10, 30 and 60 batches and two full GCs.
(in-package :cl-user)
(defparameter *retain* (make-array 6000 :initial-element nil))

(defun retain-samples (batch)
  (let ((v (make-array 25600)))
    (dotimes (i 25600)
      (setf (aref v i) (make-string 8 :initial-element #\a)))
    (egcl-ext:gc)
    (egcl-ext:gc)
    (dotimes (i 100)
      (setf (aref *retain* (+ (* batch 100) i)) (aref v (* 256 i))))))
