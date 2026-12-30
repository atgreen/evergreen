;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A class whose metaclass is a user metaclass is an instance of it
;;; (GitHub #1994): its slots exist while a superclass is still forward
;;; referenced and keep their values when it arrives; redefining the
;;; metaclass updates classes made earlier; DEFCLASS runs
;;; INITIALIZE-INSTANCE, then REINITIALIZE-INSTANCE on redefinition,
;;; which keeps the slots no option gives. Compared with SB-MOP.
#+sbcl (progn (defpackage :egcl-mop (:use) (:import-from :sb-mop #:validate-superclass) (:export #:validate-superclass)) t)
#-sbcl t
(progn (defclass umc-class (standard-class) ((messages :accessor umc-messages :initform nil) (note :initarg :note :initform :none :accessor umc-note))) t)
(progn (defmethod egcl-mop:validate-superclass ((c umc-class) (s standard-class)) t) t)
(defvar *umc-log* nil)
(progn (defmethod initialize-instance :after ((c umc-class) &key) (push (list :init (class-name c)) *umc-log*)) (defmethod reinitialize-instance :after ((c umc-class) &key) (push (list :reinit (class-name c)) *umc-log*)) t)
(progn (defclass umc-child (umc-parent) () (:metaclass umc-class)) t)
(slot-value (find-class 'umc-child) 'messages)
(progn (setf (slot-value (find-class 'umc-child) 'messages) '(hi)) (umc-messages (find-class 'umc-child)))
(progn (defclass umc-parent () ()) t)
(list (slot-value (find-class 'umc-child) 'messages) (umc-note (find-class 'umc-child)))
(reverse *umc-log*)
(progn (setf *umc-log* nil) (defclass umc-k3 () () (:metaclass umc-class)) (defclass umc-k3 () () (:metaclass umc-class)) (reverse *umc-log*))
(progn (defclass umc-k4 () () (:metaclass umc-class) (:note :first)) (setf (umc-messages (find-class 'umc-k4)) '(kept)) (defclass umc-k4 () () (:metaclass umc-class)) (list (umc-messages (find-class 'umc-k4)) (umc-note (find-class 'umc-k4))))
(progn (defclass umc-k4 () () (:metaclass umc-class) (:note :second)) (list (umc-messages (find-class 'umc-k4)) (umc-note (find-class 'umc-k4))))
(progn (defclass umc-early () () (:metaclass umc-class)) (setf (umc-messages (find-class 'umc-early)) '(early)) t)
(progn (defclass umc-class (standard-class) ((messages :accessor umc-messages :initform nil) (later :initform 7))) t)
(let ((c (find-class 'umc-early))) (list (slot-value c 'later) (umc-messages c) (slot-exists-p c 'note) (slot-exists-p c 'later)))
(progn (defclass umc-late () () (:metaclass umc-class)) (slot-value (find-class 'umc-late) 'later))
(handler-case (progn (eval '(defclass umc-bad-option () () (:metaclass umc-class) (:unknown 1))) :defined) (error () :error))
(progn (defclass umc-sub-meta (umc-class) ((extra :initform :x))) (defmethod egcl-mop:validate-superclass ((c umc-sub-meta) (s standard-class)) t) (defclass umc-sub () () (:metaclass umc-sub-meta)) (list (slot-value (find-class 'umc-sub) 'extra) (slot-value (find-class 'umc-sub) 'later)))
(progn (defclass umc-class (standard-class) ((messages :accessor umc-messages :initform nil) (later :initform 7) (latest :initform 8))) (list (slot-value (find-class 'umc-sub) 'latest) (slot-value (find-class 'umc-sub) 'extra) (slot-value (find-class 'umc-early) 'latest)))
