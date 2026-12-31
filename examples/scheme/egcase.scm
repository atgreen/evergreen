#!/usr/bin/env egscm
;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(import (scheme base) (scheme char) (scheme write) (scheme process-context)
        (nytpu getopt) (lassik string-inflection)
        (only (retropikzel alist-util) alist-get))

(define (usage port)
  (display "Usage: egcase [-h] [-s kebab|snake|camel|pascal] [--] [NAME ...]\n" port)
  (display "Convert names to kebab-case by default. With no names, read one per line.\n" port))

(define (bad-option)
  (usage (current-error-port))
  (exit 2))

(define options
  (guard (ex (else (bad-option))) (getopt "hs:")))

(define (converter style)
  (cond ((string=? style "kebab")
         (lambda (s) (string-downcase (string-inflection-lisp s))))
        ((string=? style "snake") string-inflection-underscore)
        ((string=? style "pascal") string-inflection-caps-upper)
        ((string=? style "camel")
         (lambda (s)
           (if (null? (string-inflection-split s)) ""
               (string-inflection-caps-lower s))))
        (else (bad-option))))

(if (assv #\h options)
    (usage (current-output-port))
    (let ((convert (converter (if (assv #\s options) (alist-get #\s options) "kebab"))))
      (define (emit name)
        (display (convert name))
        (newline))
      (if (assq '@ options)
          (for-each emit (alist-get '@ options))
          (let loop ()
            (let ((line (read-line)))
              (unless (eof-object? line)
                (emit line)
                (loop)))))))
