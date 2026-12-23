;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; FORMAT ~<...~> padding (#790), ~wF without d (#533), ~:T without the
;;; pretty printer (#787), and justification mixed with pretty printing
;;; directives (#789).
(list (format nil "~24,,7<~A~>" (make-string 32 :initial-element #\x))
      (format nil "~24,,7<~A~>" (make-string 20 :initial-element #\x))
      (format nil "~13,,2<~A~>" (make-string 30 :initial-element #\x))
      (format nil "~20<~A~;~A~;~A~>" "ab" "cd" "ef")
      (format nil "~21<~A~;~A~;~A~>" "ab" "cd" "ef")
      (format nil "~22<~A~;~A~;~A~>" "ab" "cd" "ef")
      (format nil "~20:<~A~;~A~>" "ab" "cd")
      (format nil "~20@<~A~;~A~>" "ab" "cd")
      (format nil "~21:@<~A~;~A~>" "ab" "cd")
      (format nil "~10,,3<~A~;~A~>" "abc" "def")
      (format nil "~10,4,3<~A~;~A~>" "abcd" "efgh")
      (format nil "~10<~A~>" "abc")
      (format nil "~10@<~A~>" "abc")
      (format nil "~10:<~A~>" "abc")
      (format nil "~10,,,'*<~A~;~A~>" "a" "b"))
;; For zero available fractional places SBCL omits the final zero.
;; Compare the rounded values here and check exact EGCL text in repl.py.
(list (format nil "~8F" -112.39999999999901d0) (format nil "~8F" -112.400000000001d0)
      (format nil "~8F" -81.1999999999999d0) (format nil "~8F" 97.400000000001d0)
      (format nil "~8F" 22.095000000000997d0) (format nil "~8F" -112.4d0)
      (= 123 (read-from-string (format nil "~4F" 123.456d0))) (format nil "~5F" 123.456d0) (format nil "~8F" 100.0000001d0)
      (format nil "~8F" 1d0) (format nil "~3F" 0.5d0) (format nil "~6F" 1/3)
      (format nil "~8,2F" 3.14159d0) (format nil "~F" 2.5d0) (= 10000000000 (read-from-string (format nil "~10F" 1d10))))
(list (let ((*print-pretty* nil)) (format nil "XX~10:TYY"))
      (let ((*print-pretty* t)) (format nil "XX~10:TYY"))
      (let ((*print-pretty* nil)) (format nil "XX~10TYY"))
      (let ((*print-pretty* nil)) (format nil "XX~3,2@:TYY")))
(mapcar (lambda (control)
          (handler-case (progn (format nil control 1 2 3) :ok)
            (error () :error)))
        '("~<XXX~1,1:TYYY~>" "~<XXX~:;YYY~>ZZZ~4,5:tWWW" "~<~:;~>~<~:>" "~<~:>~<~:;~>"
          "1~<X~<Y~:>Z~>2" "~<X~_Y~>" "~<X~:;Y~>~W" "~<X~I~>"
          "~<X~;Y~>~A" "~:<X~_Y~:>" "~<X~;Y~>~T"))
