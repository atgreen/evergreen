;;; SPDX-License-Identifier: LicenseRef-Clinger
;;; Copyright 2015 William D Clinger.
;;;
;;; Permission to copy this software, in whole or in part, to use this
;;; software for any lawful purpose, and to redistribute this software
;;; is granted subject to the restriction that all copies made of this
;;; software must include this copyright and permission notice in full.
;;;
;;; I also request that you send me a copy of any improvements that you
;;; make to this software so that they may be incorporated within it to
;;; the benefit of the Scheme community.
;;;
;; Adapted from https://github.com/scheme-requests-for-implementation/srfi-125/tree/d80d0e954480983b3e60c40041f3d0bec366e0ba/srfi
;; Evergreen stores entries in SRFI 69 tables and accepts SRFI 128 comparators.

(define-library (srfi 125)

  (export

   make-hash-table
   hash-table
   hash-table-unfold
   alist->hash-table

   hash-table?
   hash-table-contains?
   hash-table-empty?
   hash-table=?
   hash-table-mutable?

   hash-table-ref
   hash-table-ref/default

   hash-table-set!
   hash-table-delete!
   hash-table-intern!
   hash-table-update!
   hash-table-update!/default
   hash-table-pop!
   hash-table-clear!

   hash-table-size
   hash-table-keys
   hash-table-values
   hash-table-entries
   hash-table-find
   hash-table-count

   hash-table-map
   hash-table-for-each
   hash-table-map!
   hash-table-map->list
   hash-table-fold
   hash-table-prune!

   hash-table-copy
   hash-table-empty-copy
   hash-table->alist

   hash-table-union!
   hash-table-intersection!
   hash-table-difference!
   hash-table-xor!

   ;; The following procedures are deprecated by SRFI 125:

   (rename deprecated:hash                     hash)
   (rename deprecated:string-hash              string-hash)
   (rename deprecated:string-ci-hash           string-ci-hash)
   (rename deprecated:hash-by-identity         hash-by-identity)

   (rename deprecated:hash-table-equivalence-function
                                               hash-table-equivalence-function)
   (rename deprecated:hash-table-hash-function hash-table-hash-function)
   (rename deprecated:hash-table-exists?       hash-table-exists?)
   (rename deprecated:hash-table-walk          hash-table-walk)
   (rename deprecated:hash-table-merge!        hash-table-merge!)

   )

  (import (scheme base) (scheme char) (prefix (srfi 69) basic:) (srfi 128))
  (begin

(define-record-type <table>
  (%table data hash mutable?)
  hash-table?
  (data table-data set-table-data!)
  (hash table-hash)
  (mutable? hash-table-mutable?))

(define (writable-data ht)
  (unless (hash-table-mutable? ht) (error "immutable hash table" ht))
  (table-data ht))

;; Changing the contents of an identity key must not change its bucket.
(define (identity-hash key)
  (if (or (symbol? key) (char? key) (number? key)) (basic:hash key) 0))

(define (make-hash-table comparator/equiv . options)
  (let* ((cmp (and (comparator? comparator/equiv) comparator/equiv))
         (same? (if cmp (comparator-equality-predicate cmp) comparator/equiv))
         (explicit (and (not cmp) (pair? options) (procedure? (car options))
                        (car options)))
         (opts (if explicit (cdr options) options))
         ;; The portable implementation ignores unknown hints. Never
         ;; silently accept a request for different lifetime or locking.
         (size (let scan ((rest opts) (capacity 64))
                 (cond ((null? rest) capacity)
                       ((memq (car rest) '(thread-safe weak-keys weak-values
                                           ephemeral-keys ephemeral-values))
                        (error "unsupported hash table option" (car rest)))
                       ((and (exact-integer? (car rest)) (>= (car rest) 0))
                        (scan (cdr rest) (car rest)))
                       (else (scan (cdr rest) capacity)))))
         (hash (cond ((or (eq? same? eq?) (eq? same? eqv?)) identity-hash)
                     (cmp (unless (comparator-hashable? cmp)
                            (error "comparator lacks a hash function" cmp))
                          (comparator-hash-function cmp))
                     (explicit explicit)
                     ((eq? same? equal?) basic:hash)
                     ((eq? same? string=?) string-hash)
                     ((eq? same? string-ci=?) string-ci-hash)
                     ((eq? same? symbol=?) symbol-hash)
                     (else (error "missing hash function" same?)))))
    (define (checked key)
      (when cmp (comparator-check-type cmp key))
      (hash key))
    (define (bounded key bound) (modulo (checked key) bound))
    (%table (basic:make-hash-table same? bounded size) checked #t)))

(define (hash-table-copy ht . mutable)
  (%table (basic:hash-table-copy (table-data ht)) (table-hash ht)
          (and (pair? mutable) (car mutable))))

(define (hash-table-empty-copy ht)
  (let ((data (table-data ht)))
    (%table (basic:make-hash-table (basic:hash-table-equivalence-function data)
                                  (basic:hash-table-hash-function data))
            (table-hash ht) #t)))

(define (hash-table-clear! ht)
  (writable-data ht)
  (set-table-data! ht (table-data (hash-table-empty-copy ht))))

(define (hash-table-size ht) (basic:hash-table-size (table-data ht)))
(define (hash-table-contains? ht key) (basic:hash-table-exists? (table-data ht) key))
(define (hash-table-empty? ht) (zero? (hash-table-size ht)))
(define (hash-table-keys ht) (basic:hash-table-keys (table-data ht)))
(define (hash-table-values ht) (basic:hash-table-values (table-data ht)))
(define (hash-table->alist ht) (basic:hash-table->alist (table-data ht)))

;; Snapshot both lists in one traversal. Mutating procedures such as
;; prune! can safely delete entries while walking the snapshot.
(define (hash-table-entries ht)
  (let ((entries (hash-table->alist ht)))
    (values (map car entries) (map cdr entries))))

(define (hash-table-for-each proc ht)
  (for-each (lambda (entry) (proc (car entry) (cdr entry))) (hash-table->alist ht)))

(define %not-found (list 'not-found))

(define (hash-table-every proc ht)
  (call-with-values
   (lambda () (hash-table-entries ht))
   (lambda (keys vals)
     (let loop ((keys keys)
                (vals vals))
       (if (null? keys)
           #t
           (let* ((key (car keys))
                  (val (car vals))
                  (x   (proc key val)))
             (and x
                  (loop (cdr keys)
                        (cdr vals)))))))))

(define (hash-table comparator . rest)
  (let ((ht (make-hash-table comparator)))
    (let loop ((kvs rest))
      (cond
       ((null? kvs) #f)
       ((null? (cdr kvs)) (error "hash-table: wrong number of arguments"))
       ((hash-table-contains? ht (car kvs))
        (error "hash-table: two equivalent keys were provided"
               (car kvs)))
       (else (basic:hash-table-set! (writable-data ht) (car kvs) (cadr kvs))
             (loop (cddr kvs)))))
    (hash-table-copy ht)))

(define (hash-table-unfold stop? mapper successor seed comparator . rest)
  (let ((ht (apply make-hash-table comparator rest)))
    (let loop ((seed seed))
      (if (stop? seed)
          ht
          (call-with-values
           (lambda () (mapper seed))
           (lambda (key val)
             (hash-table-set! ht key val)
             (loop (successor seed))))))))

(define (alist->hash-table alist comparator/equiv . rest)
  (let ((ht (apply make-hash-table comparator/equiv rest))
        (entries (reverse alist)))
    (for-each (lambda (entry)
                (hash-table-set! ht (car entry) (cdr entry)))
              entries)
    ht))

(define (hash-table=? value-comparator ht1 ht2)
  (let ((val=? (comparator-equality-predicate value-comparator))
        (n1 (hash-table-size ht1))
        (n2 (hash-table-size ht2)))
    (and (= n1 n2)
         (hash-table-every (lambda (key val1)
                             (and (hash-table-contains? ht2 key)
                                  (val=? val1
                                         (basic:hash-table-ref/default (table-data ht2) key 'ignored))))
                           ht1)
         (hash-table-every (lambda (key val2)
                             (and (hash-table-contains? ht1 key)
                                  (val=? val2
                                         (basic:hash-table-ref/default (table-data ht1) key 'ignored))))
                           ht2))))

;;; Accessors.

(define (hash-table-ref ht key . rest)
  (let ((failure (if (null? rest) #f (car rest)))
        (success (if (or (null? rest) (null? (cdr rest))) #f (cadr rest)))
        (val (basic:hash-table-ref/default (table-data ht) key %not-found)))
    (cond ((eq? val %not-found)
           (if (and failure (procedure? failure))
               (failure)
               (error "hash-table key not found" ht key)))
          (success
           (success val))
          (else
           val))))

(define (hash-table-ref/default ht key default)
  (basic:hash-table-ref/default (table-data ht) key default))

;;; Mutators.

(define (hash-table-set! ht . rest)
  (if (= 2 (length rest))
      (basic:hash-table-set! (writable-data ht) (car rest) (cadr rest))
      (let loop ((kvs rest))
        (cond ((and (not (null? kvs))
                    (not (null? (cdr kvs))))
               (basic:hash-table-set! (writable-data ht) (car kvs) (cadr kvs))
               (loop (cddr kvs)))
              ((not (null? kvs))
               (error "hash-table-set!: wrong number of arguments"
                      (cons ht rest)))))))

(define (hash-table-delete! ht . keys)
  (let loop ((keys keys) (cnt 0))
    (cond ((null? keys) cnt)
          ((hash-table-contains? ht (car keys))
           (basic:hash-table-delete! (writable-data ht) (car keys))
           (loop (cdr keys) (+ cnt 1)))
          (else
           (loop (cdr keys) cnt)))))

(define (hash-table-intern! ht key failure)
  (if (hash-table-contains? ht key)
      (hash-table-ref ht key)
      (let ((val (failure)))
        (hash-table-set! ht key val)
        val)))

(define (hash-table-update! ht key updater . rest)
  (hash-table-set! ht
                   key
                   (updater (apply hash-table-ref ht key rest))))

(define (hash-table-update!/default ht key updater default)
  (hash-table-set! ht key (updater (basic:hash-table-ref/default (table-data ht) key default))))

(define (hash-table-pop! ht)
  (call/cc
    (lambda (return)
      (hash-table-for-each
        (lambda (key value)
          (hash-table-delete! ht key)
          (return key value))
        ht)
      (error "hash-table-pop!: hash table is empty" ht))))

(define (hash-table-find proc ht failure)
  (call-with-values
   (lambda () (hash-table-entries ht))
   (lambda (keys vals)
     (let loop ((keys keys)
                (vals vals))
       (if (null? keys)
           (failure)
           (let* ((key (car keys))
                  (val (car vals))
                  (x   (proc key val)))
             (or x
                 (loop (cdr keys)
                       (cdr vals)))))))))

(define (hash-table-count pred ht)
  (call-with-values
   (lambda () (hash-table-entries ht))
   (lambda (keys vals)
     (let loop ((keys keys)
                (vals vals)
                (n 0))
       (if (null? keys)
           n
           (let* ((key (car keys))
                  (val (car vals))
                  (x   (pred key val)))
             (loop (cdr keys)
                   (cdr vals)
                   (if x (+ n 1) n))))))))

;;; Mapping and folding.

(define (hash-table-map proc comparator ht)
  (let ((result (make-hash-table comparator)))
    (hash-table-for-each
     (lambda (key val)
       (hash-table-set! result key (proc val)))
     ht)
    result))

(define (hash-table-map->list proc ht)
  (call-with-values
   (lambda () (hash-table-entries ht))
   (lambda (keys vals)
     (map proc keys vals))))

(define (hash-table-map! proc ht)
  (hash-table-for-each (lambda (key val)
                         (basic:hash-table-set! (writable-data ht) key (proc key val)))
                       ht))

(define (hash-table-fold proc init ht)
  (if (hash-table? proc)
      (hash-table-fold init ht proc)
      (call-with-values
       (lambda () (hash-table-entries ht))
       (lambda (keys vals)
         (let loop ((keys keys)
                    (vals vals)
                    (x    init))
           (if (null? keys)
               x
               (loop (cdr keys)
                     (cdr vals)
                     (proc (car keys) (car vals) x))))))))

(define (hash-table-prune! proc ht)
  (hash-table-for-each (lambda (key val)
                         (if (proc key val)
                             (basic:hash-table-delete! (writable-data ht) key)))
                       ht))

;;; Hash tables as sets.

(define (hash-table-union! ht1 ht2)
  (hash-table-for-each
   (lambda (key2 val2)
     (if (not (hash-table-contains? ht1 key2))
         (basic:hash-table-set! (writable-data ht1) key2 val2)))
   ht2)
  ht1)

(define (hash-table-intersection! ht1 ht2)
  (hash-table-for-each
   (lambda (key1 val1)
     (if (not (hash-table-contains? ht2 key1))
         (basic:hash-table-delete! (writable-data ht1) key1)))
   ht1)
  ht1)

(define (hash-table-difference! ht1 ht2)
  (hash-table-for-each
   (lambda (key1 val1)
     (if (hash-table-contains? ht2 key1)
         (basic:hash-table-delete! (writable-data ht1) key1)))
   ht1)
  ht1)

(define (hash-table-xor! ht1 ht2)
  (hash-table-for-each
   (lambda (key2 val2)
     (if (hash-table-contains? ht1 key2)
         (basic:hash-table-delete! (writable-data ht1) key2)
         (basic:hash-table-set! (writable-data ht1) key2 val2)))
   ht2)
  ht1)

;; SRFI 69 compatibility names required by SRFI 125.
(define (deprecated:hash obj . ignored) (default-hash obj))
(define (deprecated:string-hash obj . ignored) (string-hash obj))
(define (deprecated:string-ci-hash obj . ignored) (string-ci-hash obj))
(define deprecated:hash-by-identity deprecated:hash)
(define (deprecated:hash-table-equivalence-function ht)
  (basic:hash-table-equivalence-function (table-data ht)))
(define deprecated:hash-table-hash-function table-hash)
(define deprecated:hash-table-exists? hash-table-contains?)
(define (deprecated:hash-table-walk ht proc) (hash-table-for-each proc ht))
(define deprecated:hash-table-merge! hash-table-union!)
))
