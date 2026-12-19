;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Stack exhaustion signals STORAGE-CONDITION on threads and fibers too.
;;; Each top-level form prints one line. run.sh compares with the .expected file.

(defpackage :stack-tests (:use :cl))
(in-package :stack-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defun deep (n) (1+ (deep (1+ n))))
(defvar *depth* 0)
(defun deep-special (n) (let ((*depth* n)) (1+ (deep-special (1+ n)))))
(defun two (a b) (list a b))
(defun catching (thunk) (lambda () (handler-case (funcall thunk) (storage-condition () :caught))))

(check "thread" (egcl-thread:join-thread (egcl-thread:make-thread (catching (lambda () (deep 0))))))
(check "thread-again" (egcl-thread:join-thread
                       (egcl-thread:make-thread (lambda () (loop repeat 3 collect (funcall (catching (lambda () (deep 0)))))))))
(check "thread-special" (egcl-thread:join-thread (egcl-thread:make-thread (catching (lambda () (deep-special 0))))))
(check "threads" (let ((ts (loop repeat 3 collect (egcl-thread:make-thread (catching (lambda () (deep 0)))))))
                   (mapcar #'egcl-thread:join-thread ts)))
(check "thread-arity" (egcl-thread:join-thread
                       (egcl-thread:make-thread (lambda () (handler-case (funcall 'two 1) (program-error () :caught))))))
(check "fiber" (let ((f (egcl-fiber:make-fiber (catching (lambda () (deep 0))))))
                 (egcl-fiber:run-fibers (list f) :carrier-count 1)
                 (egcl-fiber:fiber-join f)))
(check "fiber-large" (let ((f (egcl-fiber:make-fiber (catching (lambda () (deep 0))) :stack-size (* 4 1024 1024))))
                       (egcl-fiber:run-fibers (list f) :carrier-count 1)
                       (egcl-fiber:fiber-join f)))
(check "fibers" (let ((fs (loop repeat 3 collect (egcl-fiber:make-fiber
                                                   (catching (lambda () (egcl-fiber:fiber-yield) (deep 0) (egcl-fiber:fiber-yield)))))))
                  (egcl-fiber:run-fibers fs :carrier-count 2)
                  (mapcar #'egcl-fiber:fiber-join fs)))
(check "main-after" (funcall (catching (lambda () (deep 0)))))
