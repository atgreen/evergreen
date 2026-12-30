;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The golden T2 corpus. Each hosted tier compiles the library with this
;;; script, so the library is most of what the hashes cover. MAIN has a
;;; natural loop for the OSR tier.
(defun golden-fact (n) (if (< n 2) 1 (* n (golden-fact (1- n)))))
(defun main ()
  (let ((sum 0))
    (dotimes (i 1000) (setf sum (+ sum i)))
    (print (list sum (golden-fact 20)))))
