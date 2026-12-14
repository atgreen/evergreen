;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun accumulate (xs n seed)
  (dotimes (i n seed)
    (setf seed (+ seed (aref xs (logand i 3))))))

(defun main (n)
  (accumulate (vector 1 2 3 4) n 0))

;; One long call dominates branch samples while most invocations are short.
(defun mixed (n)
  (let ((xs (vector 1 2 3 4)) (sum 0))
    (dotimes (i 256)
      (setf sum (accumulate xs 2 sum)))
    (accumulate xs n sum)))
