;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let* ((out (make-string-output-stream)) (e (make-echo-stream (make-string-input-stream "abc def") out))) (list (read-char e) (peek-char nil e) (read-char e) (get-output-stream-string out)))
(let* ((out (make-string-output-stream)) (e (make-echo-stream (make-string-input-stream "line1
rest") out))) (list (read-line e) (get-output-stream-string out)))
(let* ((out (make-string-output-stream)) (e (make-echo-stream (make-string-input-stream "x") out))) (write-string "w" e) (list (read-char e) (read-char e nil :eof) (get-output-stream-string out)))
(let* ((in (make-string-input-stream "q")) (out (make-string-output-stream)) (e (make-echo-stream in out))) (list (eq (echo-stream-input-stream e) in) (eq (echo-stream-output-stream e) out) (type-of e) (input-stream-p e) (output-stream-p e) (streamp e)))
