;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

;; Same recurrence and iteration count as Miser's tools/benchmark.lisp.
(defun decay (n)
  (let ((x 1d0))
    (dotimes (i n x)
      (setf x (* (+ x 0.25d0) 0.5d0)))))

(defun run ()
  (unless (eql (decay 1000000) 0.25d0)
    (error "Wrong recurrence result.")))
