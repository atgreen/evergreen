;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (setf sum (step-sum sum i)))))

(defun step-sum (a b) (+ (sum-pair a b) 1))
(defun sum-pair (a b) (+ a b))
