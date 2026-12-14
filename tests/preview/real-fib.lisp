;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Leave the input and return type open to exercise speculative arithmetic.
(defun fib (n)
  (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))

(defun main (n)
  (values (fib n)
          (if (< 3/2 2) 1 0)
          (if (= 1/2 0.5) 1 0)
          (if (<= -0.0 0 0.0d0) 1 0)
          (if (> 16777217 16777216.0) 1 0)
          (if (/= 1.0 2 1) 1 0)
          (if (>= 1/10 0.1d0) 1 0)
          (let ((x 1))
            (if (< x (progn (setq x 2) x)) x 0))
          (if (< 1/10 0.1d0) 1 0)
          (if (< 16777217 16777216.0) 1 0)
          (if (< -0.0 0) 1 0)
          (if (< -4611686018427387904 4611686018427387903) 1 0)))
