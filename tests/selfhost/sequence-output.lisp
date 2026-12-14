;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun write-probe ()
    (let* ((out (make-string-output-stream))
           (chars (list #\a #\b #\c))
           (vector (vector #\x #\y #\z)))
      (list (eq chars (write-sequence chars out :start 1))
            (eq vector (write-sequence vector out :end 2))
            (write-sequence "λtest" out :start 0 :end 1)
            (terpri out)
            (equal (get-output-stream-string out) "bcxyλ
")))))
(defmacro write-sample () (list 'quote (write-probe)))
(defun main () (values (write-sample) (write-probe)))
