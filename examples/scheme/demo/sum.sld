;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(define-library (demo sum)
  (export (rename plus add) double! state)
  (import (scheme base))
  (begin
    (define count 0)
    (define (plus x y) (+ x y))
    (define (state) count)
    (define (helper x)
      (set! count (+ count 1))
      (+ x x))
    (define-syntax double!
      (syntax-rules ()
        ((_ arg) (helper arg))))))
