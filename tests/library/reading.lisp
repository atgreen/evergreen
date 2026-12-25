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
#(1 #("nested" 3) (4 5))
#*101
#0*
#7*01
#7*10
(list #* #*0 #*1)
(read-from-string "#*1101 rest")
(read-from-string "(#*1 #*01)")
(handler-case (read-from-string "#2*100") (reader-error () :invalid))
(handler-case (read-from-string "#3*") (reader-error () :invalid))
(handler-case (read-from-string "#*0102") (reader-error () :invalid))
(let ((*read-suppress* t)) (read-from-string "#4*11100"))
(not (null (get-dispatch-macro-character #\# #\*)))
(let ((v (make-array 3 :fill-pointer 2 :initial-contents '(9 8 7)))) v)
(let ((v (vector nil))) (setf (aref v 0) v) (write-to-string v :circle t))
(read-from-string "#*010 rest" t nil :preserve-whitespace t)
;; Exact expansions can finish early. At and beyond a halfway point
;; the reader must still round once to the requested precision.
(mapcar (lambda (text) (multiple-value-list (integer-decode-float (read-from-string text))))
        '("1.5" "-0.125d0" "32.0" "1.000000059604644775390625" "1.000000059604644775390626"
          "1.00000011920928955078125" "1.0000000000000002220446049250313080847263336181640625d0"))
;; Only top-level token boundaries consume following whitespace.
(with-input-from-string (s "(a (b c))  d  ") (list (read-preserving-whitespace s) (file-position s) (read s) (file-position s)))
(with-input-from-string (s "#(a b)  1  ") (list (read s) (read-preserving-whitespace s) (file-position s)))
(let ((x (read-from-string "(#1=(a . #1#) #1# #2=nil #2#)"))) (list (eq (car x) (cdar x)) (eq (car x) (cadr x)) (cddr x)))
(handler-case (read-from-string "#1#") (error () :missing))
(handler-case (read-from-string "(#1=nil #1=2)") (error () :duplicate))
