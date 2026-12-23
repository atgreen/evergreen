;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((s (make-broadcast-stream))) (list (file-length s) (file-position s) (file-string-length s "abc") (stream-external-format s)))
(with-open-file (s "broadcast.txt" :direction :output :if-exists :supersede) (let ((out (make-broadcast-stream (make-string-output-stream) s))) (write-string "abc" out) (finish-output out) (list (file-position out) (file-length out) (file-string-length out "xyz"))))
(mapcar (lambda (fn) (handler-case (funcall fn 7) (type-error (c) (type-error-datum c)))) (list #'stream-element-type #'interactive-stream-p))
(handler-case (finish-output nil nil) (program-error () :caught))
(handler-case (read-sequence (make-string 3) (make-string-input-stream "abc") :end -1) (type-error (c) (type-error-datum c)))
