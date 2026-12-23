;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((*read-suppress* t) (*read-eval* nil)) (mapcar (lambda (s) (multiple-value-list (read-from-string s))) '("." "(.)" "#:." "#10'(.)" "#8.(error)" "#r." "#a(..)" "#10000000000000(a)" "#3P123" "#0\\ " "#=nil" "##" "(#1=)")))
(let ((*read-suppress* t)) (mapcar (lambda (s) (handler-case (read-from-string s) (reader-error () :invalid))) '("')" "#<" "# " "#)")))
(let ((*readtable* (copy-readtable)) (*read-suppress* t) (seen nil)) (set-dispatch-macro-character #\# #\? (lambda (s c n) (declare (ignore s c)) (setf seen (list n *read-suppress*)))) (list (read-from-string "#123?") seen))
(mapcar (lambda (s) (handler-case (read-from-string s nil) (end-of-file () :incomplete))) '("(" "#(" "#S(" "|abc" "'"))
(mapcar #'read-from-string '("#0()" "#4(a b)" "#3(1 2 3)"))
(let ((v (read-from-string "#3((x))"))) (list (length v) (eq (aref v 0) (aref v 2))))
(mapcar (lambda (s) (handler-case (read-from-string s) (reader-error () :invalid))) '("(.)" "(a . b c)" "#3()" "#1(a b)"))
(mapcar (lambda (s) (handler-case (read-from-string s) (reader-error () :invalid))) (list ".." "(...)" "1/0" (string #\Backspace) (string #\Rubout)))
(list (symbol-name (read-from-string "#:.")) (symbol-name (read-from-string "|..|")) (read-from-string "(a . b)"))
