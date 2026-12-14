;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Shared by the host driver and the first target macro library.
(in-package #:cl-user)

(defmacro when (test &body body)
  (list 'if test (cons 'progn body) nil))

(defmacro unless (test &body body)
  (list 'if test nil (cons 'progn body)))
