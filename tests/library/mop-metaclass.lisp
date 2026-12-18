;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; User metaclasses (GitHub #384, #762): DEFCLASS :METACLASS with a user
;;; subclass of STANDARD-CLASS, its slots on the class and its class
;;; options as their initargs, VALIDATE-SUPERCLASS, and
;;; DIRECT-/EFFECTIVE-SLOT-DEFINITION-CLASS with extra slot options.
;;; Compared with SB-MOP.
#+sbcl (progn (defpackage :egcl-mop (:use) (:import-from :sb-mop #:validate-superclass #:direct-slot-definition-class #:effective-slot-definition-class #:standard-direct-slot-definition #:standard-effective-slot-definition #:class-direct-slots #:class-slots #:slot-definition-name #:finalize-inheritance) (:export #:validate-superclass #:direct-slot-definition-class #:effective-slot-definition-class #:standard-direct-slot-definition #:standard-effective-slot-definition #:class-direct-slots #:class-slots #:slot-definition-name #:finalize-inheritance)) t)
#-sbcl t
(progn (defclass mm-class (standard-class) ((note :initarg :note :initform :none :accessor mm-note))) t)
(progn (defmethod egcl-mop:validate-superclass ((c mm-class) (s standard-class)) t) t)
(progn (defclass mm-slot (egcl-mop:standard-direct-slot-definition)
         ((unit :initarg :unit :initform nil :reader mm-slot-unit))) t)
(progn (defclass mm-effective (egcl-mop:standard-effective-slot-definition) ()) t)
(progn (defmethod egcl-mop:direct-slot-definition-class ((c mm-class) &rest initargs)
         (declare (ignore initargs)) (find-class 'mm-slot))
       (defmethod egcl-mop:effective-slot-definition-class ((c mm-class) &rest initargs)
         (declare (ignore initargs)) (find-class 'mm-effective))
       t)
(progn (defclass mm-thing () ((width :initarg :width :unit :mm) (depth :initarg :depth))
         (:metaclass mm-class) (:note :hi))
       (defclass mm-plain () () (:metaclass mm-class))
       (egcl-mop:finalize-inheritance (find-class 'mm-thing))
       t)
(let ((c (find-class 'mm-thing)))
  (list (mm-note c) (mm-note (find-class 'mm-plain))
        (class-name (class-of c)) (typep c 'mm-class) (typep c 'standard-class)
        (slot-value (make-instance 'mm-thing :width 3) 'width)
        (class-name (class-of (make-instance 'mm-thing)))
        (mapcar (lambda (s) (list (egcl-mop:slot-definition-name s) (mm-slot-unit s)
                                  (class-name (class-of s))))
                (egcl-mop:class-direct-slots c))
        (sort (mapcar (lambda (s) (list (egcl-mop:slot-definition-name s) (class-name (class-of s))))
                      (egcl-mop:class-slots c))
              #'string< :key (lambda (r) (symbol-name (first r))))))
(progn (setf (mm-note (find-class 'mm-plain)) :changed) (mm-note (find-class 'mm-plain)))
(progn (defmethod mm-which ((c mm-class)) :mine) (defmethod mm-which ((c standard-class)) :std)
       (list (mm-which (find-class 'mm-thing)) (mm-which (find-class 'mm-class))))
(progn (defclass mm-bad-meta (standard-class) ()) t)
(handler-case (progn (eval '(defclass mm-bad () () (:metaclass mm-bad-meta))) :defined)
  (error () :error))
