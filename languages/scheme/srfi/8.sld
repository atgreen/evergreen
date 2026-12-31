;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(define-library (srfi 8)
  (import (scheme base))
  (export receive)
  (begin
    (define-syntax receive
      (syntax-rules ()
        ((_ formals producer body ...)
         (call-with-values (lambda () producer) (lambda formals body ...)))))))
