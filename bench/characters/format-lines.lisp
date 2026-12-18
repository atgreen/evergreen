;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defun format-lines (n)
  (let ((s (make-string-output-stream)))
    (dotimes (i n) (format s "~&~D" 42))
    (let ((text (get-output-stream-string s)))
      (unless (and (= (length text) (1- (* n 3)))
                   (loop for i below (length text)
                         always (eql (char text i) (case (mod i 3) (0 #\4) (1 #\2) (2 #\Newline)))))
        (error "Incorrect formatted output"))
      (length text))))
(format-lines 50000)
(dotimes (i 5) (time (format-lines 20000)))
(write-line "LINES-PASSED")
