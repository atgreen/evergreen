;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun twice (n) (+ n n))
(defun my-aref (array &rest indices) (apply #'aref array indices))
(defun main ()
  (with-input-from-string (in "ab")
    (let ((ops '(twice car reverse)) (fn #'values) (p nil))
      (setf (getf p :x) (my-aref #(0 21) 1))
      (funcall fn (funcall (first ops) (getf p :x))
                  (funcall (second ops) '(3))
                  (funcall (third ops) '(1 2))
                  (char-code (peek-char nil in)) (char-code (read-char in))))))
