;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\! #\\) (set-syntax-from-char #\? #\|) (list (symbol-name (read-from-string "ab!c")) (symbol-name (read-from-string "?abc|")) (read-from-string "\"a!\"b\"")))
(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\\ #\X) (set-syntax-from-char #\| #\X) (list (symbol-name (read-from-string "\\x")) (symbol-name (read-from-string "|x"))))
(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\; #\() (set-syntax-from-char #\! #\") (list (read-from-string ";a b)") (read-from-string "!abc!")))
(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\! #\Space) (set-syntax-from-char #\Space #\x) (list (read-from-string "!abc!def") (handler-case (read-from-string " abc") (reader-error () :invalid))))
(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\! #\#) (set-dispatch-macro-character #\! #\? (lambda (s c n) (declare (ignore s c)) n)) (list (read-from-string "!x2a") (read-from-string "!12?") (null (get-dispatch-macro-character #\# #\?))))
(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\! #\,) (set-syntax-from-char #\? #\`) (eval (read-from-string "?(a !(* 2 3))")))
(let ((*readtable* (copy-readtable nil))) (set-syntax-from-char #\Newline #\;) (read-from-string (format nil "~%2~%0")))
