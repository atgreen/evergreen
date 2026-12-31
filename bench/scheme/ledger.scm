;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; Sum exact amounts by account, preserving the order of first appearance.
(import (scheme base) (scheme read) (scheme write))
(let loop ((totals '()))
  (let ((account (read)))
    (if (eof-object? account)
        (for-each (lambda (entry) (write entry) (newline)) (reverse totals))
        (let ((amount (read)) (entry (assq account totals)))
          (unless (rational? amount) (error "missing or invalid amount" account))
          (if entry
              (begin (set-cdr! entry (+ (cdr entry) amount)) (loop totals))
              (loop (cons (cons account amount) totals)))))))
