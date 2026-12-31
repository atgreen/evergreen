;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(define-library (srfi 2)
  (export and-let*)
  (import (scheme base))
  (begin
    (define-syntax and-let*
      (syntax-rules ()
        ((_ ()) #t)
        ((_ () first rest ...) (let () first rest ...))
        ((_ ((name value))) value)
        ((_ ((value))) value)
        ((_ (name)) name)
        ((_ ((name value) more ...) body ...)
         (let ((name value)) (and name (and-let* (more ...) body ...))))
        ((_ ((value) more ...) body ...)
         (and value (and-let* (more ...) body ...)))
        ((_ (name more ...) body ...)
         (and name (and-let* (more ...) body ...)))))))
