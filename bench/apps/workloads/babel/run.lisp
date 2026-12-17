;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Babel: encode a mixed-script string as UTF-8 and UTF-16 and decode it again.
(in-package :bench-app)

(defun text ()
  (let ((out (make-string-output-stream)))
    (dotimes (i 20000)
      (write-string "Evergreen Héλ" out)
      (write-char (code-char (+ #x4e00 (mod i 512))) out)
      (write-char (code-char #x1F332) out))
    (get-output-stream-string out)))

(defun run ()
  (let ((s (text)) (octets 0))
    (dotimes (i 10)
      (dolist (encoding '(:utf-8 :utf-16le))
        (let ((bytes (babel:string-to-octets s :encoding encoding)))
          (incf octets (length bytes))
          (unless (string= s (babel:octets-to-string bytes :encoding encoding))
            (error "Round trip changed the string.")))))
    (unless (= octets 10800000)
      (error "Wrong octet count."))))
