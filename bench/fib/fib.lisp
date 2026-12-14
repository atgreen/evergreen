;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun fib (n)
  (declare (type fixnum n) (optimize (speed 3) (safety 1) (debug 0)))
  (if (< n 2)
      n
      (+ (fib (- n 1)) (fib (- n 2)))))
