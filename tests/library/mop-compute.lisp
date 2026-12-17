;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; COMPUTE-SLOTS, COMPUTE-EFFECTIVE-SLOT-DEFINITION and
;;; COMPUTE-DEFAULT-INITARGS as a user metaclass's customization points
;;; (GitHub #762), compared with SB-MOP.
#+sbcl (progn (defpackage :egcl-mop (:use) (:import-from :sb-mop #:validate-superclass #:compute-slots #:compute-effective-slot-definition #:compute-default-initargs #:class-slots #:slot-definition-name #:slot-definition-initform #:standard-effective-slot-definition #:effective-slot-definition-class #:finalize-inheritance) (:export #:validate-superclass #:compute-slots #:compute-effective-slot-definition #:compute-default-initargs #:class-slots #:slot-definition-name #:slot-definition-initform #:standard-effective-slot-definition #:effective-slot-definition-class #:finalize-inheritance)) t)
#-sbcl t
(progn (defclass cm (standard-class) ()) t)
(progn (defmethod egcl-mop:validate-superclass ((c cm) (s standard-class)) t) t)
(progn (defclass tagged-slot (egcl-mop:standard-effective-slot-definition) ((tag :initform nil :accessor slot-tag))) t)
(progn (defmethod egcl-mop:effective-slot-definition-class ((c cm) &rest r) (declare (ignore r)) (find-class 'tagged-slot)) t)
(progn (defvar *seen* nil) t)
(progn (defmethod egcl-mop:compute-effective-slot-definition ((c cm) name directs)
  (let ((e (call-next-method)))
    (push (list name (length directs)) *seen*)
    (setf (slot-tag e) (list :from (length directs)))
    e)) t)
(progn (defmethod egcl-mop:compute-default-initargs ((c cm))
  (append (call-next-method) (list (list :b '42 (lambda () 42))))) t)
(progn (defclass cbase () ((a :initarg :a :initform 1)) (:metaclass cm)) t)
(progn (defclass cthing (cbase) ((a :initform 2) (b :initarg :b)) (:metaclass cm)) t)
(progn (egcl-mop:finalize-inheritance (find-class 'cthing)) t)
(list (sort (mapcar (lambda (s) (list (egcl-mop:slot-definition-name s) (slot-tag s) (egcl-mop:slot-definition-initform s)))
                           (egcl-mop:class-slots (find-class 'cthing)))
                   #'string< :key (lambda (r) (symbol-name (car r))))
             (sort (remove-duplicates (copy-list *seen*) :test #'equal) #'string< :key (lambda (r) (symbol-name (car r))))
             (let ((o (make-instance 'cthing))) (list (slot-value o 'a) (slot-value o 'b)))
             (slot-value (make-instance 'cthing :b 5) 'b))
