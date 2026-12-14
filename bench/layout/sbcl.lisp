;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)
(defstruct probe value)
(declaim (optimize (speed 3) (safety 1)))
(defun list-car (x) (declare (list x)) (car x))
(defun checked-car (x) (car x))
(defun checked-endp (x) (endp x))
(defun call-any (f) (funcall f))
(defun read-probe (p) (probe-value p))
(dolist (fn '(list-car checked-car checked-endp call-any read-probe))
  (disassemble fn))
