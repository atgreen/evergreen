;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; Print a byte frequency table for the file named on the command line.
(import (scheme base) (scheme file) (scheme process-context) (scheme write))
(define counts (make-vector 256 0))
(call-with-port (open-binary-input-file (cadr (command-line)))
  (lambda (in)
    (let loop ((b (read-u8 in)))
      (unless (eof-object? b)
        (vector-set! counts b (+ 1 (vector-ref counts b)))
        (loop (read-u8 in))))))
(write counts)
(newline)
