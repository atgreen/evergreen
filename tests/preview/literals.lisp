;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun cycle () '#1=(:start . #1#))
(defun shared () '(#2=(a . b) #2#))
(defun leaves ()
  '(-4611686018427387904 4611686018427387903 #\Z "λ" nil :ok (a b . c)))

(defun main ()
  (let* ((x (cycle))
         (y (shared))
         (z (leaves))
         (first x))
    (values (eq x (cdr x))
            (eq (car y) (car (cdr y)))
            (eq (cycle) x)
            (eq (car x) :start)
            (eq first (progn (setf first nil) x))
            (funcall #'eq first nil)
            (car x) y z)))
