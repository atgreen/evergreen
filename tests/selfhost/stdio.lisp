;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun io-probe ()
    (let ((*standard-input* (make-string-input-stream "abc"))
          (*standard-output* (make-string-output-stream)))
      (write-char (peek-char))
      (write-string (read-line))
      (format t "~A" 42)
      (get-output-stream-string *standard-output*))))
(defmacro sample () (list 'quote (io-probe)))
(defun main ()
  (write-string "err" *error-output*)
  (write-string "out")
  (list (sample) (io-probe) (peek-char) (read-line) (multiple-value-list (read-line))
        (read-char nil nil :eof)))
