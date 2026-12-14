;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(declaim (ftype (function ((integer 0 37)) (values (integer 0 24157817) &optional)) fib))
(defun fib (n)
  (declare (type fixnum n) (optimize (speed 3) (safety 0) (debug 0)))
  (if (< n 2)
      n
      (+ (fib (- n 1)) (fib (- n 2)))))
