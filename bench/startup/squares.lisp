;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)

(defun show-squares ()
  "Exercise a function compiled after the base image was loaded."
  (let ((numbers (loop for i from 1 to 100 collect i)))
    (format t "~D~%" (loop for number in numbers sum (* number number)))))
