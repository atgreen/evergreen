;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (i)
  (format nil "~D ~D ~D ~D"
          (char-code (char "1234567890abcdefÿ" i))
          (char-code (schar "1234567890abcdefλ" i))
          (char-code (char "1234567890abcdef😀" i))
          (char-code (char (format nil "1234567890abcdef~A" #\😀) i))))

(defun via-aref (i)
  (aref "Aλ😀" i))

(defun snapshot (i)
  (let ((s "αβ"))
    (char s (progn (setf s "cd") i))))
