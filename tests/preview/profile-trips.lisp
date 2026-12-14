;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; The inner call suspends the same loop in its caller. Every second
;; completion is short, every other completion is long.
(defun nested (n again)
  (dotimes (i n n)
    (if (eq i 0) (if again (nested 2 nil) nil) nil)))

(defun main (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (setf sum (+ sum (nested 16 t))))))

(defun mutated (n)
  (dotimes (i n i)
    (dotimes (j 1)
      (setf i (+ i 1)))))

(defun boundaries ()
  (values (dotimes (i 0 i)) (dotimes (i 1 i)) (dotimes (i 3 i))
          (dotimes (i 4 i)) (dotimes (i 15 i)) (dotimes (i 16 i))))
