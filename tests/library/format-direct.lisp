;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(let ((s (make-string-output-stream))) (close s) (handler-case (format s "~D" 17) (stream-error () :closed)))
(with-output-to-string (s) (write-char #\x s) (format s "~F" 1.5d0) (format s "~&~D" 17))
(let ((s (make-string-output-stream))) (let ((*standard-output* s)) (format t "id=~D" 17)) (get-output-stream-string s))
(let ((s (make-string-output-stream))) (let ((*standard-output* s)) (format (make-synonym-stream '*standard-output*) "~A" "ok")) (get-output-stream-string s))
