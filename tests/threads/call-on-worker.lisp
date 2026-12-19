;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; EGCL-PRIM::%CALL-ON-WORKER runs a function for its waiting caller, as
;;; that thread (eg2-zt7e.78). CURRENT-THREAD names the caller, and an
;;; unhandled condition in the worker is signalled again in the caller.
;;; Each top-level form prints one line. run.sh compares with the .expected file.

(defpackage :worker-tests (:use :cl))
(in-package :worker-tests)

(defmacro check (name form)
  `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e) (princ-to-string e))))))

(define-condition worker-failure (error) ((code :initarg :code :reader failure-code)))
(defvar *failure* (make-condition 'worker-failure :code 7))
(defun deep (n) (1+ (deep (1+ n))))
(defun on-worker (thunk) (egcl-prim::%call-on-worker thunk))

(check "current-thread" (eq (egcl-thread:current-thread) (on-worker #'egcl-thread:current-thread)))
(check "nested-current-thread"
       (eq (egcl-thread:current-thread)
           (on-worker (lambda () (on-worker #'egcl-thread:current-thread)))))
(check "worker-threads" (on-worker (lambda () (list (egcl-thread:thread-alive-p (egcl-thread:current-thread))
                                                    (eq (egcl-thread:current-thread) (car (egcl-thread:all-threads)))
                                                    (length (egcl-thread:all-threads))))))
(check "handled-inside" (on-worker (lambda () (handler-case (error "inside") (error (e) (princ-to-string e))))))
(check "simple-error" (on-worker (lambda () (error "boom ~D" 1))))
(check "runtime-error" (on-worker (lambda () (car (symbol-value '*failure*)))))
(check "same-condition" (handler-case (on-worker (lambda () (error *failure*)))
                          (worker-failure (e) (list (eq e *failure*) (failure-code e)))))
(check "nested-error" (on-worker (lambda () (on-worker (lambda () (error "deep"))))))
(check "storage-condition" (handler-case (on-worker (lambda () (deep 0)))
                             (storage-condition (e) (type-of e))))
(check "after" (on-worker (lambda () (+ 40 2))))
