;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage #:loop-worker (:use #:cl))
(in-package #:loop-worker)

(defvar *calls* 0)

(defun accumulate-step (n sum step)
  (incf *calls*)
  (dotimes (i n sum)
    (setq sum (+ sum step))))

(defun signal-loop (n x)
  (dotimes (i n x)
    (setq x (uiop/launch-program::%signal-to-exit-code x))))

(defun allocate-loop (n keep)
  (let ((last nil))
    (dotimes (i n)
      (setq last (cons i keep)))
    last))

(defun bounded-counter (n)
  (let ((sum 0))
    (declare (type (integer 0 50000000) sum))
    (dotimes (i n sum)
      (setq sum (1+ sum)))))
