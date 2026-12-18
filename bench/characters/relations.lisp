;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

(defun in-range (c) (char<= #\a c #\z))
(defun same-case (c) (char-equal c #\x))
(defun exact (c x) (char= c x))
(defun check-chars (n)
  (let ((hits 0))
    (dotimes (i n)
      (let ((c (char "Xx7λ" (logand i 3))))
        (when (in-range c) (incf hits))
        (when (same-case c) (incf hits))
        (when (exact c #\λ) (incf hits))))
    (unless (= hits n) (error "Wrong count"))
    hits))
(check-chars 40000)
(time (check-chars 2000000))
(write-line "RELATIONS-PASSED")
