;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

;; The sample contributes one quarter of a constant input of 8.
(defun low-pass (n state sample)
  (dotimes (i n state)
    (setf state (+ (* state 0.75d0) sample))))

(defun run ()
  (unless (< (abs (- (low-pass 500000 0d0 2d0) 8d0)) 1d-12)
    (error "Wrong low-pass filter result")))
