;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((i 1)) (list (with-input-from-string (s "abc" :start i :index i) (read-char s)) i))
(let ((i 1)) (catch 'abort (with-input-from-string (s "abc" :index i) (read-char s) (read-char s) (throw 'abort nil))) i)
(let ((s (make-string-output-stream))) (dotimes (i 80) (write-char #\x s)) (list (file-position s) (length (get-output-stream-string s)) (file-position s)))
(let ((*readtable* (copy-readtable))) (set-syntax-from-char #\x #\Space) (with-input-from-string (s "xxa") (peek-char t s)))
(let ((*readtable* (copy-readtable))) (set-syntax-from-char #\Space #\a) (with-input-from-string (s " a") (char-code (peek-char t s))))
(with-input-from-string (input "abc") (with-output-to-string (out) (let ((s (make-echo-stream input out))) (peek-char #\b s) (unread-char (read-char s) s) (read-char s) (read-char s))))
(let ((s (make-concatenated-stream (make-string-input-stream "") (make-string-input-stream "x")))) (list (not (null (listen s))) (read-char s)))
