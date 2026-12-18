;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

(defun print-offsets ()
  (let ((*print-base* 16) (*print-radix* nil) (*print-pretty* nil))
    (with-output-to-string (out)
      (dotimes (i 65536)
        (prin1 (- i 32768) out)
        (terpri out)))))

(defparameter *offsets*
  (with-output-to-string (out)
    (dotimes (i 65536)
      (format out "~X~%" (- i 32768)))))

(unless (string= (time (print-offsets)) *offsets*)
  (error "Incorrect hexadecimal output"))
(format t "~&OUTPUT-PASSED~%")
