;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage #:math (:use #:cl) (:export #:add #:subtract))
(in-package #:math)
(defmacro private-add (a b) (list '+ a b))
(declaim (inline add))
(defun add (a b) (private-add a b))
(defun subtract (a b) (- a b))
