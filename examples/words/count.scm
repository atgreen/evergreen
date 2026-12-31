;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(import (scheme base) (scheme write))

;; Keep a sorted list of (word . count) pairs.
(define (add-word word counts)
  (cond ((null? counts) (list (cons word 1)))
        ((string=? word (caar counts))
         (cons (cons word (+ 1 (cdar counts))) (cdr counts)))
        ((string<? word (caar counts)) (cons (cons word 1) counts))
        (else (cons (car counts) (add-word word (cdr counts))))))

(define (finish chars counts)
  (if (null? chars) counts
      (add-word (list->string (reverse chars)) counts)))

(define (word-counts)
  (let loop ((chars '()) (counts '()))
    (let ((ch (read-char)))
      (cond ((eof-object? ch) (finish chars counts))
            ((memv ch '(#\space #\tab #\newline #\return))
             (loop '() (finish chars counts)))
            (else (loop (cons ch chars) counts))))))

(for-each (lambda (entry)
            (display (car entry))
            (display " ")
            (write (cdr entry))
            (newline))
          (word-counts))
