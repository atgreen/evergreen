;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Exercise a forward call through the current binding.
#+egcl
(defun main (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (setf sum (add sum i)))))

(defun increment (x) (add x 1))
(defun add (a b) (+ a b))
