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

(defun forward-item (key row &optional default)
  (funcall (reader-record-item row) key row default))

(defun linked-forward (key row)
  (forward-item key row))

(defun read-item (x)
  (list (reader-record-item x)))

(defun read-item-indirect (x)
  (declare (notinline reader-record-item))
  (list (reader-record-item x)))

(defun sum-row (x)
  (declare (optimize (speed 3) (safety 1)))
  (+ (reader-record-pad x) (reader-record-item x)))

(defun read-both (x)
  (list (reader-record-pad x) (reader-record-item x)))

(defun read-separate (x y)
  (list (reader-record-pad x) (reader-record-item y)))

(defun read-wide (a b c d x f y)
  (declare (ignore b c d f))
  (values a (reader-record-pad x) (reader-record-item y)
          (reader-record-item x) (reader-record-pad y)))

(defvar *optional-defaults* 0)

(defun optional-step (x &optional (y (incf *optional-defaults*) supplied))
  (values (+ x y) supplied))

(defun optional-stack (a b c d e f &optional (g a supplied))
  (declare (ignore b c d e f))
  (values g supplied))

;; Hot only on worker threads: tests/asdf/live-entry.py checks that the
;; leaf reaches T2 while they run, and that workers leave the entry
;; counter of a function with a rest list alone.
(defun parallel-leaf (x)
  (logand (+ (* x 7) 3) 65535))

(defun parallel-drive (n)
  (let ((s 0))
    (dotimes (i n s)
      (setq s (parallel-leaf (+ s i))))))

(defun parallel-rest (x &rest more)
  (if more (car more) x))

(defun parallel-rest-drive (n)
  (let ((s 0))
    (dotimes (i n s)
      (setq s (parallel-rest i)))))
