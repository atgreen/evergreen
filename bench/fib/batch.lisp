;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun bench-fib (n count)
  (let ((sum 0))
    (dotimes (i count sum)
      (setq sum (+ sum (fib n))))))
