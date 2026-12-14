;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun add (a b) (+ a b))
(define-compiler-macro add (a b) (list '- a b))
(defun main (x)
  (declare (notinline add))
  (funcall #'add x 1))
