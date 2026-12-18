;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Takeuchi's function: deep non-tail recursion with three arguments.
(in-package :bench-app)

(defun tak (x y z)
  (if (not (< y x))
      z
      (tak (tak (1- x) y z) (tak (1- y) z x) (tak (1- z) x y))))

(defun run ()
  (let ((sum 0))
    (dotimes (i 200)
      (incf sum (tak 18 12 6)))
    (unless (= sum 1400)
      (error "Wrong TAK sum."))))
