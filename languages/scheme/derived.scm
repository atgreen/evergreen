;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(define-syntax when
  (syntax-rules ()
    ((_ test first rest ...) (if test (begin first rest ...)))))

(define-syntax unless
  (syntax-rules ()
    ((_ test first rest ...) (if test (if #f #f) (begin first rest ...)))))

(define-syntax case
  (syntax-rules ()
    ((_ key clause more ...)
     (let ((value key)) (%choose value clause more ...)))))

(define-syntax %choose
  (syntax-rules (else =>)
    ((_ value) (if #f #f))
    ((_ value (else => proc)) (proc value))
    ((_ value (else first rest ...)) (begin first rest ...))
    ((_ value ((datum ...) => proc) more ...)
     (if (memv value '(datum ...)) (proc value) (%choose value more ...)))
    ((_ value ((datum ...) first rest ...) more ...)
     (if (memv value '(datum ...)) (begin first rest ...) (%choose value more ...)))))

(define-syntax do
  (syntax-rules ()
    ((_ ((var init step ...) ...) (done result ...) command ...)
     (let loop ((var init) ...)
       (if done
           (begin (if #f #f) result ...)
           (begin command ... (loop (%step var step ...) ...)))))))

(define-syntax %step
  (syntax-rules ()
    ((_ var) var)
    ((_ var update) update)))

(define-syntax let*-values
  (syntax-rules ()
    ((_ () first rest ...) (let () first rest ...))
    ((_ ((params init) more ...) body ...)
     (call-with-values (lambda () init)
       (lambda params (let*-values (more ...) body ...))))))

;; Create every initializer in the original scope. Each expansion
;; introduces a distinct private producer before binding any parameters.
(define-syntax let-values
  (syntax-rules ()
    ((_ groups body ...) (%producers groups () () body ...))))

(define-syntax %producers
  (syntax-rules ()
    ((_ () bindings groups body ...)
     (let bindings (let*-values groups body ...)))
    ((_ ((params init) more ...) (binding ...) (group ...) body ...)
     (%producers (more ...) (binding ... (produce (lambda () init)))
                 (group ... (params (produce))) body ...))))
