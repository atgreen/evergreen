;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :init-source (:use :cl) (:export :*order* :*absent* :*value* :peek :*home*))
(in-package :init-source)

(defvar *order* nil "Load trace.")
(defvar *absent*)
(defvar *home* (package-name *package*))
(defvar *value*)
(defun peek () *value*)

(defmacro stamp () 11)
(defvar *value* (progn (push (stamp) *order*) 12))
(defvar *value* (error "repeated DEFVAR evaluated its initializer"))
(defparameter *value* (progn (push (peek) *order*) 13))
(defmacro stamp () 99)
