;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)
(load (merge-pathnames "../sample.lisp" *load-truename*))
(declaim (optimize (speed 3) (safety 1) (debug 0))
         (notinline step-one)
         (ftype (function (fixnum) (values fixnum &optional)) step-one))
(defun step-one (x)
  (declare (fixnum x))
  (the fixnum (1+ x)))
(defun chain (x limit)
  (declare (fixnum x limit))
  (loop while (< x limit) do (setf x (step-one x)))
  x)
(let ((n (ash 1 22)))
  (sample (lambda () (chain 17 (+ n 17))) n (+ n 17))
  (write-line "VERIFIED"))
