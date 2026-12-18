;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :bench-app)

(defun checksum (packet count seed)
  (let ((sum seed))
    (dotimes (i count sum)
      (incf sum (aref packet i)))))

(defparameter *packet* (make-array 4097 :element-type '(unsigned-byte 8)
                                        :initial-element 123))
(defun run ()
  (dotimes (k 16384)
    (let ((count (+ 4080 (mod k 18))))
      (unless (= (checksum *packet* count (- k)) (- (* count 123) k))
        (error "Bad packet sum at ~D" k)))))
