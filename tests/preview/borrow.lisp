;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun read-pair (pair) (car pair))
(defun pair-fields (pair) (values (car pair) (cdr pair)))
(defun reader (x y) (let ((p (cons x y))) (read-pair p)))
(defun borrow (x y) (let ((p (cons x y))) (pair-fields p)))
(defun main () (borrow 3 4))

(defun heat (n)
  (let ((sum 0))
    (dotimes (i n sum)
      (setq sum (+ sum (borrow i n))))))
