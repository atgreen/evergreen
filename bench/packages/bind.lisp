;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Include the call through a dynamic binding and its restoration.
(in-package :cl-user)
(defparameter *binding-value* -1)
(declaim (notinline binding-value))
(defun binding-value () *binding-value*)
(defun bind-values (n)
  (let ((sum 0))
    (dotimes (i n)
      (let ((*binding-value* i))
        (incf sum (binding-value))))
    (unless (and (= sum (truncate (* n (1- n)) 2))
                 (= -1 (binding-value)))
      (error "Wrong binding or restoration"))
    sum))
(bind-values 100000)
(dotimes (i 5) (time (bind-values 500000)))
(write-line "BIND-PASSED")
