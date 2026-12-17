;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; SLOT-VALUE, (SETF SLOT-VALUE), SLOT-BOUNDP and SLOT-MAKUNBOUND through
;;; SLOT-VALUE-USING-CLASS and kin for instances of a user metaclass
;;; (GitHub #762), including initialization and accessors, compared with
;;; SB-MOP. Standard classes keep their direct path.
#+sbcl (progn (defpackage :egcl-mop (:use) (:import-from :sb-mop #:validate-superclass #:direct-slot-definition-class #:standard-direct-slot-definition #:class-direct-slots #:slot-value-using-class #:slot-boundp-using-class #:slot-makunbound-using-class #:slot-definition-name) (:export #:validate-superclass #:direct-slot-definition-class #:standard-direct-slot-definition #:class-direct-slots #:slot-value-using-class #:slot-boundp-using-class #:slot-makunbound-using-class #:slot-definition-name)) t)
#-sbcl t
(progn (defclass my-class (standard-class) ()) t)
(progn (defmethod egcl-mop:validate-superclass ((c my-class) (s standard-class)) t) t)
(progn (defclass my-direct-slot (egcl-mop:standard-direct-slot-definition)
  ((unit :initarg :unit :reader slot-unit))) t)
(progn (defmethod egcl-mop:direct-slot-definition-class ((c my-class) &rest initargs)
  (declare (ignore initargs)) (find-class 'my-direct-slot)) t)
(progn (defvar *log* nil) t)
(progn (defmethod egcl-mop:slot-value-using-class ((c my-class) instance slotd)
  (list :via-class (call-next-method))) t)
(progn (defmethod (setf egcl-mop:slot-value-using-class) (value (c my-class) instance slotd)
  (push (list :set (egcl-mop:slot-definition-name slotd) value) *log*)
  (call-next-method (* 2 value) c instance slotd)) t)
(progn (defmethod egcl-mop:slot-boundp-using-class ((c my-class) instance slotd)
  (push (list :boundp (egcl-mop:slot-definition-name slotd)) *log*)
  (call-next-method)) t)
(progn (defclass thing () ((width :initarg :width :unit :mm :accessor thing-width) (depth)) (:metaclass my-class)) t)
(let ((o (make-instance 'thing :width 3)))
  (list (slot-value o 'width)
               (slot-unit (first (egcl-mop:class-direct-slots (find-class 'thing))))
               (progn (setf (slot-value o 'width) 10) (slot-value o 'width))
               (thing-width o)
               (slot-boundp o 'depth)
               (progn (slot-makunbound o 'width) (slot-boundp o 'width))
               (reverse *log*)))
(progn (defclass sv-plain () ((a :initarg :a) (b :allocation :class :initform 7))) t)
(let ((o (make-instance 'sv-plain :a 1)))
  (list (slot-value o 'a) (slot-value o 'b) (progn (setf (slot-value o 'b) 8) (slot-value o 'b))
        (slot-boundp o 'a) (progn (slot-makunbound o 'a) (slot-boundp o 'a))))
