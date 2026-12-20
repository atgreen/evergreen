;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun scale (x) (* x 5))

(defun counted (n)
  (let ((s 0))
    (dotimes (i n s) (setf s (scale i)))))

;; Keep a heap object live across the signal and count cleanup effects.
(defun probe (n)
  (let ((cell (list 0)))
    (let ((result (handler-case
                      (unwind-protect (counted (if (= n 0) 1.5 n))
                        (incf (car cell)))
                    (arithmetic-error () -1))))
      (list result (car cell)))))
