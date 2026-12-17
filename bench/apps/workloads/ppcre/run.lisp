;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; CL-PPCRE: parse synthetic Apache access-log lines and tally them.
(in-package :bench-app)

(defun log-line (i)
  (format nil "10.0.~D.~D - - [17/Dec/2026:10:~2,'0D:~2,'0D +0000] \"GET /page/~D HTTP/1.1\" ~D ~D"
          (mod i 7) (mod i 251) (mod i 60) (mod (* 7 i) 60) (mod i 977)
          (nth (mod i 5) '(200 200 304 404 500)) (* 13 (mod i 1000))))

(defun run ()
  (let ((scanner (cl-ppcre:create-scanner
                  "^([^ ]+) [^ ]+ [^ ]+ \\[[^\\]]+\\] \".*?\" ([0-9]{3}) (?:[0-9]+|-)$"))
        (clients (make-hash-table :test 'equal))
        (statuses (make-hash-table :test 'equal)))
    (dotimes (i 100000)
      (multiple-value-bind (match fields) (cl-ppcre:scan-to-strings scanner (log-line i))
        (unless match (error "Malformed log line."))
        (incf (gethash (aref fields 0) clients 0))
        (incf (gethash (aref fields 1) statuses 0))))
    (unless (and (= (hash-table-count clients) 1757)
                 (equal (mapcar (lambda (s) (gethash s statuses)) '("200" "304" "404" "500"))
                        '(40000 20000 20000 20000)))
      (error "Wrong log totals."))))
