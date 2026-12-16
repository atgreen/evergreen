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

(defstruct reader-record pad item)
(defstruct other-record pad item)

(defun read-item (x)
  (list (reader-record-item x)))

(defun read-item-indirect (x)
  (declare (notinline reader-record-item))
  (list (reader-record-item x)))

(defvar *optional-defaults* 0)

(defun optional-step (x &optional (y (incf *optional-defaults*) supplied))
  (values (+ x y) supplied))

(defun optional-stack (a b c d e f &optional (g a supplied))
  (declare (ignore b c d e f))
  (values g supplied))
