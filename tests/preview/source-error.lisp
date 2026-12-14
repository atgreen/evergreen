;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :preview-location (:use :cl))
(in-package :preview-location)
(eval-when (:load-toplevel :execute)
  ;; A skipped conditional and multibyte text must not shift the line. λ🦀
  #+sbcl (defun skipped (x x) x)
  (progn
    (defun duplicate (x x) x)))
