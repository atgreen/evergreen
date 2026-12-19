;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Write the access log the timed part reads. Miser's log workload reads
;;;; the 10,000-line Elastic sample; this one is synthetic so that it needs
;;;; no download, with the same fields, quoting and status mix.
(asdf:load-system :cl-ppcre)

(in-package :bench-app)

(defparameter *log-path* (merge-pathnames "bench-app-access.log" (uiop:temporary-directory)))

(defparameter *agents*
  #("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/32.0.1700.107 Safari/537.36"
    "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_9_1) AppleWebKit/537.73.11 (KHTML, like Gecko) Version/7.0.1 Safari/537.73.11"
    "UniversalFeedParser/4.2-pre-314-svn +http://feedparser.org/"
    "-"))

(defparameter *statuses* #(200 200 200 200 200 200 200 304 404 200 301 200 206 200 500 200 403 416))

(with-open-file (out *log-path* :direction :output :if-exists :supersede)
  (dotimes (i 40000)
    (let ((status (aref *statuses* (mod (* 7 i) (length *statuses*)))))
      (format out "~D.~D.~D.~D - - [17/May/2015:~2,'0D:~2,'0D:~2,'0D +0000] \"GET /~A/~D HTTP/1.1\" ~D ~A \"~A\" \"~A\"~%"
              (+ 10 (mod i 3)) (mod i 7) (mod (* 3 i) 11) (mod (* 13 i) 23)
              (mod i 24) (mod (* 7 i) 60) (mod (* 11 i) 60)
              (if (evenp i) "blog/tags" "images") (mod i 977)
              status (if (= status 304) "-" (* 13 (mod i 1000)))
              (if (zerop (mod i 3)) "-" "http://semicomplete.com/presentations/logstash")
              (aref *agents* (mod i (length *agents*)))))))
