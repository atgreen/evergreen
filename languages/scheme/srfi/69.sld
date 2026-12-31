;; Adapted from https://github.com/scheme-requests-for-implementation/srfi-69/blob/c9c3604c1818f3f27cf54b43e77c327a02a6c53f/srfi-69.html
;; Copyright © Panu Kalliokoski (2005). See SRFI-NOTICES.txt.
;; SPDX-License-Identifier: MIT

(define-library (srfi 69)
  (import (scheme base) (scheme char) (scheme complex) (scheme inexact) (scheme cxr))
  (export make-hash-table hash-table? alist->hash-table
          hash-table-equivalence-function hash-table-hash-function
          hash-table-ref hash-table-ref/default hash-table-set!
          hash-table-delete! hash-table-exists? hash-table-update!
          hash-table-update!/default hash-table-size hash-table-keys
          hash-table-values hash-table-walk hash-table-fold
          hash-table->alist hash-table-copy hash-table-merge! hash
          string-hash string-ci-hash hash-by-identity)
  (begin

(define *default-bound* (- (expt 2 29) 3))

(define (%string-hash s bound)
  (let ((hash 31)
        (len (string-length s)))
    (do ((index 0 (+ index 1)))
      ((>= index len) (modulo hash bound))
      (set! hash (modulo (+ (* 37 hash)
                            (char->integer (string-ref s index)))
                         *default-bound*)))))

(define (string-hash s . maybe-bound)
  (let ((bound (if (null? maybe-bound) *default-bound* (car maybe-bound))))
    (%string-hash s bound)))

(define (string-ci-hash s . maybe-bound)
  (let ((bound (if (null? maybe-bound) *default-bound* (car maybe-bound))))
    (string-hash (string-foldcase s) bound)))

(define (symbol-hash s . maybe-bound)
  (let ((bound (if (null? maybe-bound) *default-bound* (car maybe-bound))))
    (%string-hash (symbol->string s) bound)))

;; Bound the total traversal of pairs and vectors. Equal cyclic graphs
;; give the same prefix even when their sharing differs.
(define (hash obj . maybe-bound)
  (let ((bound (if (null? maybe-bound) *default-bound* (car maybe-bound)))
        (remaining 256))
    (define (mix h n) (modulo (+ (* 257 h) n) *default-bound*))
    (define (sequence v len ref)
      (let loop ((i 0) (h len))
        (if (or (= i len) (= remaining 0))
            h
            (loop (+ i 1) (mix h (visit (ref v i)))))))
    (define (visit x)
      (if (= remaining 0)
          571
          (begin
            (set! remaining (- remaining 1))
            (cond ((integer? x) (modulo (exact x) *default-bound*))
                  ((string? x) (string-hash x))
                  ((symbol? x) (symbol-hash x))
                  ((real? x)
                   (cond ((finite? x)
                          (let ((v (exact x))) (mix (numerator v) (denominator v))))
                         ((nan? x) 7)
                         ((positive? x) 11)
                         (else 13)))
                  ((number? x)
                   (let ((r (visit (real-part x)))) (mix r (visit (imag-part x)))))
                  ((char? x) (char->integer x))
                  ((bytevector? x) (sequence x (bytevector-length x) bytevector-u8-ref))
                  ((vector? x) (sequence x (vector-length x) vector-ref))
                  ((pair? x) (let ((a (visit (car x)))) (mix a (visit (cdr x)))))
                  ((null? x) 0)
                  ((not x) 2)
                  (else 1)))))
    (modulo (visit obj) bound)))

(define hash-by-identity hash)

(define %make-hash-node cons)
(define %hash-node-set-value! set-cdr!)
(define %hash-node-key car)
(define %hash-node-value cdr)

(define-record-type <srfi-hash-table>
  (%make-hash-table size hash compare associate entries)
  hash-table?
  (size hash-table-size hash-table-set-size!)
  (hash hash-table-hash-function)
  (compare hash-table-equivalence-function)
  (associate hash-table-association-function)
  (entries hash-table-entries hash-table-set-entries!))

(define *default-table-size* 64)

(define (appropriate-hash-function-for comparison)
  (or (and (eq? comparison eq?) hash-by-identity)
      (and (eq? comparison string=?) string-hash)
      (and (eq? comparison string-ci=?) string-ci-hash)
      hash))

(define (make-hash-table . args)
  (let* ((comparison (if (null? args) equal? (car args)))
         (hash
           (if (or (null? args) (null? (cdr args)))
             (appropriate-hash-function-for comparison) (cadr args)))
         (size
           (if (or (null? args) (null? (cdr args)) (null? (cddr args)))
             *default-table-size* (caddr args)))
         (association
           (or (and (eq? comparison eq?) assq)
               (and (eq? comparison eqv?) assv)
               (and (eq? comparison equal?) assoc)
               (letrec
                 ((associate
                    (lambda (val alist)
                      (cond ((null? alist) #f)
                            ((comparison val (caar alist)) (car alist))
                            (else (associate val (cdr alist)))))))
                 associate))))
    (%make-hash-table 0 hash comparison association (make-vector (max 1 size) '()))))

(define (%hash-table-hash hash-table key)
  ((hash-table-hash-function hash-table)
     key (vector-length (hash-table-entries hash-table))))

(define (%hash-table-find entries associate hash key)
  (associate key (vector-ref entries hash)))

(define (%hash-table-add! entries hash key value)
  (vector-set! entries hash
               (cons (%make-hash-node key value)
                     (vector-ref entries hash))))

(define (%hash-table-delete! entries compare hash key)
  (let ((entrylist (vector-ref entries hash)))
    (cond ((null? entrylist) #f)
          ((compare key (caar entrylist))
           (vector-set! entries hash (cdr entrylist)) #t)
          (else
            (let loop ((current (cdr entrylist)) (previous entrylist))
              (cond ((null? current) #f)
                    ((compare key (caar current))
                     (set-cdr! previous (cdr current)) #t)
                    (else (loop (cdr current) current))))))))

(define (%hash-table-walk proc entries)
  (do ((index (- (vector-length entries) 1) (- index 1)))
    ((< index 0)) (for-each proc (vector-ref entries index))))

(define (%hash-table-maybe-resize! hash-table)
  (let* ((old-entries (hash-table-entries hash-table))
         (hash-length (vector-length old-entries)))
    (if (> (hash-table-size hash-table) hash-length)
      (let* ((new-length (* 2 hash-length))
             (new-entries (make-vector new-length '()))
             (hash (hash-table-hash-function hash-table)))
        (%hash-table-walk
          (lambda (node)
            (%hash-table-add! new-entries
                              (hash (%hash-node-key node) new-length)
                              (%hash-node-key node) (%hash-node-value node)))
          old-entries)
        (hash-table-set-entries! hash-table new-entries)))))

(define (hash-table-ref hash-table key . maybe-default)
  (cond ((%hash-table-find (hash-table-entries hash-table)
                           (hash-table-association-function hash-table)
                           (%hash-table-hash hash-table key) key)
         => %hash-node-value)
        ((null? maybe-default)
         (error "hash-table-ref: no value associated with" key))
        (else ((car maybe-default)))))

(define (hash-table-ref/default hash-table key default)
  (hash-table-ref hash-table key (lambda () default)))

(define (hash-table-set! hash-table key value)
  (let ((hash (%hash-table-hash hash-table key))
        (entries (hash-table-entries hash-table)))
    (cond ((%hash-table-find entries
                             (hash-table-association-function hash-table)
                             hash key)
           => (lambda (node) (%hash-node-set-value! node value)))
          (else (%hash-table-add! entries hash key value)
                (hash-table-set-size! hash-table
                                       (+ 1 (hash-table-size hash-table)))
                (%hash-table-maybe-resize! hash-table)))))

(define (hash-table-update! hash-table key function . maybe-default)
  (let ((hash (%hash-table-hash hash-table key))
        (entries (hash-table-entries hash-table)))
    (cond ((%hash-table-find entries
                             (hash-table-association-function hash-table)
                             hash key)
           => (lambda (node)
                (%hash-node-set-value!
                  node (function (%hash-node-value node)))))
          ((null? maybe-default)
           (error "hash-table-update!: no value exists for key" key))
          (else (%hash-table-add! entries hash key
                                  (function ((car maybe-default))))
                (hash-table-set-size! hash-table
                                       (+ 1 (hash-table-size hash-table)))
                (%hash-table-maybe-resize! hash-table)))))

(define (hash-table-update!/default hash-table key function default)
  (hash-table-update! hash-table key function (lambda () default)))

(define (hash-table-delete! hash-table key)
  (if (%hash-table-delete! (hash-table-entries hash-table)
                           (hash-table-equivalence-function hash-table)
                           (%hash-table-hash hash-table key) key)
    (hash-table-set-size! hash-table (- (hash-table-size hash-table) 1))))

(define (hash-table-exists? hash-table key)
  (and (%hash-table-find (hash-table-entries hash-table)
                         (hash-table-association-function hash-table)
                         (%hash-table-hash hash-table key) key) #t))

(define (hash-table-walk hash-table proc)
  (%hash-table-walk
    (lambda (node) (proc (%hash-node-key node) (%hash-node-value node)))
    (hash-table-entries hash-table)))

(define (hash-table-fold hash-table f acc)
  (hash-table-walk hash-table
                       (lambda (key value) (set! acc (f key value acc))))
  acc)

(define (alist->hash-table alist . args)
  (let* ((comparison (if (null? args) equal? (car args)))
         (hash
           (if (or (null? args) (null? (cdr args)))
             (appropriate-hash-function-for comparison) (cadr args)))
         (size
           (if (or (null? args) (null? (cdr args)) (null? (cddr args)))
             (max *default-table-size* (* 2 (length alist))) (caddr args)))
         (hash-table (make-hash-table comparison hash size)))
    (for-each
      (lambda (elem)
        (hash-table-update!/default
          hash-table (car elem) (lambda (x) x) (cdr elem)))
      alist)
    hash-table))

(define (hash-table->alist hash-table)
  (hash-table-fold hash-table
                   (lambda (key val acc) (cons (cons key val) acc)) '()))

(define (hash-table-copy hash-table)
  (let ((new (make-hash-table (hash-table-equivalence-function hash-table)
                              (hash-table-hash-function hash-table)
                              (max *default-table-size*
                                   (* 2 (hash-table-size hash-table))))))
    (hash-table-walk hash-table
                     (lambda (key value) (hash-table-set! new key value)))
    new))

(define (hash-table-merge! hash-table1 hash-table2)
  (hash-table-walk
    hash-table2
    (lambda (key value) (hash-table-set! hash-table1 key value)))
  hash-table1)

(define (hash-table-keys hash-table)
  (hash-table-fold hash-table (lambda (key val acc) (cons key acc)) '()))

(define (hash-table-values hash-table)
  (hash-table-fold hash-table (lambda (key val acc) (cons val acc)) '()))
  ))
