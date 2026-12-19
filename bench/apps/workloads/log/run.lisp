;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Log analysis, ported from Miser's tests/bench/benchmarks/log: read an
;;;; Apache access log from a file line by line, match each line with
;;;; CL-PPCRE and tally clients and statuses. Unlike ppcre, the input comes
;;;; through file READ-LINE.
(in-package :bench-app)

(defun run ()
  (let ((scanner (cl-ppcre:create-scanner
                  "^([^ ]+) [^ ]+ [^ ]+ \\[[^\\]]+\\] \".*?\" ([0-9]{3}) (?:[0-9]+|-) "))
        (clients (make-hash-table :test 'equal))
        (statuses (make-hash-table :test 'equal)))
    ;; Miser opens its sample as Latin-1. This log is ASCII, and EGCL's
    ;; OPEN rejects :LATIN-1 with a FILE-ERROR.
    (with-open-file (in *log-path*)
      (loop for line = (read-line in nil) while line
            do (multiple-value-bind (match fields) (cl-ppcre:scan-to-strings scanner line)
                 (unless match
                   (error "Malformed access log entry."))
                 (incf (gethash (aref fields 0) clients 0))
                 (incf (gethash (aref fields 1) statuses 0)))))
    (unless (and (= 5313 (hash-table-count clients))
                 (equal '(24444 2222 2222 2223 2222 2222 2222 2223)
                        (loop for status in '("200" "206" "301" "304" "403" "404" "416" "500")
                              collect (gethash status statuses))))
      (error "Unexpected access log totals."))))
