;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Check restoration after one million temporary bindings per sample.
(in-package :cl-user)
(defparameter *outer-variable* :old)
(defun bind-values (n symbols values)
  (let ((sum 0))
    (dotimes (i n)
      (progv symbols values
        (incf sum *outer-variable*)))
    (unless (and (= sum n) (eq *outer-variable* :old)) (error "wrong result"))))
(bind-values 10000 '(*outer-variable*) '(1))
(dotimes (k 4) (time (bind-values 1000000 '(*outer-variable*) '(1))))
(write-line "BIND-PASSED")
