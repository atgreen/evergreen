;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (n) (sum-with #'add-one n))
(defun sum-with (fn n)
  (let ((sum 0))
    (dotimes (i n sum)
      (incf sum (funcall fn i)))))
(defun add-one (x) (1+ x))
