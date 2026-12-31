;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defparameter *previous* nil)
(defparameter *current* nil)
(defparameter *capture* (let ((offset 40)) (lambda () offset)))

(defun run-sum (x)
  (setf *previous* *current* *current* x)
  (+ x (funcall *capture*)))
