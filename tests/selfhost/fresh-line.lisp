;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main ()
  (let ((stream (make-string-output-stream)))
    (values (fresh-line stream)
            (progn (write-string "one" stream) (fresh-line stream))
            (fresh-line stream)
            (progn
              (format stream "~&two~&~&three")
              (apply #'format stream "~&~A~&" '(4))
              (get-output-stream-string stream))
            (format nil "~&a~&~&b~%~&c")
            (with-output-to-string (s)
              (format s "x")
              (format s "~&y")
              (format s "~%~&z")))))
