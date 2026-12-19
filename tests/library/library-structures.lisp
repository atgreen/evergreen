;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A DEFSTRUCT in a bundled library file, EGCL-CONCURRENCY's
;;; SEMAPHORE-NOTIFICATION, has its type at run time: TYPE-OF, TYPEP with
;;; a computed type, CLASS-OF, EQUALP and #S printing (eg2-zt7e.76).
;;; SBCL gets an equivalent definition.
#+sbcl (progn (defpackage :egcl-concurrency (:use :cl) (:export #:semaphore-notification #:make-semaphore-notification #:semaphore-notification-status #:semaphore-notification-p)) (let ((*package* (find-package :egcl-concurrency))) (eval (read-from-string "(defstruct (semaphore-notification (:constructor make-semaphore-notification ()) (:copier nil)) (status nil))"))) t)
#-sbcl t
(let ((n (egcl-concurrency:make-semaphore-notification))) (list (type-of n) (typep n 'egcl-concurrency:semaphore-notification) (typep n (car (list 'egcl-concurrency:semaphore-notification))) (typep 3 (car (list 'egcl-concurrency:semaphore-notification))) (class-name (class-of n)) (typep n 'structure-object) (egcl-concurrency:semaphore-notification-p n)))
(let ((n (egcl-concurrency:make-semaphore-notification))) (list (equalp n (egcl-concurrency:make-semaphore-notification)) (progn (setf (egcl-concurrency:semaphore-notification-status n) t) (equalp n (egcl-concurrency:make-semaphore-notification))) (prin1-to-string n)))
(progn (defgeneric ls-kind (x)) (defmethod ls-kind ((x egcl-concurrency:semaphore-notification)) :notification) (defmethod ls-kind ((x t)) :other) (list (ls-kind (egcl-concurrency:make-semaphore-notification)) (ls-kind 1)))
(subtypep 'egcl-concurrency:semaphore-notification 'structure-object)
