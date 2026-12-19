;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with terminate.expected.
;;;
;;; EGCL-THREAD:TERMINATE-THREAD unwinds a thread at its next safepoint,
;;; running its cleanups, whether it is computing or parked. JOIN-THREAD
;;; then reports it failed, as SB-THREAD's does by default.

(defpackage :terminate-tests (:use :cl))
(in-package :terminate-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defvar *cleaned* nil)
(defvar *started* nil)

(defun terminated (body)
  (setf *cleaned* nil *started* nil)
  (let ((th (egcl-thread:make-thread
             (lambda () (unwind-protect (progn (setf *started* t) (funcall body))
                          (setf *cleaned* t))))))
    (loop until *started* do (egcl-thread:thread-yield))
    (sleep 0.05)
    (egcl-thread:terminate-thread th)
    (list (handler-case (progn (egcl-thread:join-thread th :timeout 10) :joined)
            (error () :failed))
          *cleaned*
          (egcl-thread:thread-alive-p th))))

(check "busy" (terminated (lambda () (loop))))
(check "sleeping" (terminated (lambda () (loop (sleep 0.01)))))
(check "waiting" (terminated (lambda ()
                               (let ((m (egcl-thread:make-mutex)) (cv (egcl-thread:make-condition-variable)))
                                 (egcl-thread:with-mutex (m) (loop (egcl-thread:condition-wait cv m)))))))
(check "finished" (let ((th (egcl-thread:make-thread (lambda () 7))))
                    (egcl-thread:join-thread th)
                    (eq th (egcl-thread:terminate-thread th))))
(check "self" (let ((th (egcl-thread:make-thread
                          (lambda () (egcl-thread:terminate-thread (egcl-thread:current-thread)) :not-reached))))
                (handler-case (egcl-thread:join-thread th :timeout 10) (error () :failed))))
(check "main" (egcl-thread:terminate-thread (first (egcl-thread:all-threads))))
(check "survivor" (egcl-thread:join-thread (egcl-thread:make-thread (lambda () :fine))))
