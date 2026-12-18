;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Doubly recursive calls and fixnum arithmetic, with no declarations.
(in-package :bench-app)

(defun fib (n)
  (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))

(defun run ()
  (unless (= (fib 32) 2178309)
    (error "Wrong Fibonacci number.")))
