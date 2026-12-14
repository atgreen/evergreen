;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage #:compile-probe (:use #:cl))
(in-package #:compile-probe)
(defconstant +delta+ 2)
(eval-when (:compile-toplevel)
  (defun offset (form) (list '+ form +delta+)))
(defmacro advance (x) (offset x))
(defstruct point x y)
(defun total (pt) (+ (point-x pt) (point-y pt)))
(defun main (x) (let ((p (make-point :x (advance x) :y 1))) (values (total p) (next x))))
(defun next (x) (+ 1 x))
