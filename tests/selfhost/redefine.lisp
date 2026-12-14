;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun reader (x) (1+ x))
(defun (setf reader) (v x) (+ v x))
(defun direct (x) (reader x))
(defparameter *saved* (fdefinition 'reader))
(defparameter *before* (direct 1))
(fmakunbound 'reader)
(defparameter *during* (handler-case (direct 1) (undefined-function () :missing)))
(defun reader (x) (return-from reader (values (+ x 10) :new)))
(defun (setf reader) (v x) (- v x))
(defun main ()
  (values *before* *during* (funcall *saved* 5)
          (multiple-value-list (direct 5))
          (funcall (fdefinition '(setf reader)) 9 2)))
