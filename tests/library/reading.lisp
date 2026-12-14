;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(with-input-from-string (s "(a b) 42 \"x\"") (list (read s) (read s) (read s) (read s nil :eof)))
(with-input-from-string (s "foo bar") (list (read s) (read-char s)))
(with-input-from-string (s "1 2 (3) ] tail") (list (read-delimited-list #\] s) (read s)))
(with-input-from-string (s "]") (read-delimited-list #\] s))
(with-output-to-string (s) (pprint-fill s '(1 2 3)))
(with-output-to-string (s) (pprint-linear s '(a "b") nil))
(with-output-to-string (s) (pprint-tabular s 7))
(list (pprint-newline :fill) (pprint-indent :block 2) (pprint-tab :line 1 1))
(let ((table (copy-pprint-dispatch nil))) (set-pprint-dispatch 'integer (lambda (s x) (format s "<~a>" x)) 0 table) (list (nth-value 1 (pprint-dispatch 5 table)) (nth-value 1 (pprint-dispatch "s" table)) (with-output-to-string (s) (funcall (pprint-dispatch 5 table) s 5))))
(let ((table (copy-pprint-dispatch nil))) (set-pprint-dispatch 'integer (lambda (s x) (format s "a~a" x)) 0 table) (set-pprint-dispatch '(integer 0 9) (lambda (s x) (format s "b~a" x)) 5 table) (with-output-to-string (s) (funcall (pprint-dispatch 5 table) s 5)))
(handler-case (read-from-string "cl:no-such-thing-xyz") (reader-error (c) (list :reader (typep c 'package-error) (typep c 'parse-error))))
(handler-case (read-from-string "cl:no-such-thing-xyz") (package-error (c) (list :package (typep c 'reader-error) (package-name (package-error-package c)))))
(handler-case (read-from-string "no-such-pkg-xyz::foo") (reader-error (c) (list :reader (typep c 'package-error))))
(find-symbol "NO-SUCH-THING-XYZ" :cl)
