;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The metaobject protocol's generic functions (AMOP 5.5). The readers
;;; are in the MOP library; these are generic so a metaclass can
;;; specialize them. The library calls them for classes whose metaclass
;;; is a user class.
(defpackage :egcl-mop-protocol (:use :common-lisp))
(in-package :egcl-mop-protocol)

(defgeneric (setf documentation) (value object doc-type))
(defmethod (setf documentation) (value object doc-type)
  (egcl::%store-documentation object doc-type value))

(defgeneric (setf class-name) (name class))
(defmethod (setf class-name) (name (class class))
  (egcl-mop::set-class-name class name))

;;; The class of the slot definitions DEFCLASS makes for CLASS.
(defgeneric egcl-mop:direct-slot-definition-class (class &rest initargs))
(defmethod egcl-mop:direct-slot-definition-class ((class class) &rest initargs)
  (declare (ignore initargs))
  (find-class 'egcl-mop:standard-direct-slot-definition))

(defgeneric egcl-mop:effective-slot-definition-class (class &rest initargs))
(defmethod egcl-mop:effective-slot-definition-class ((class class) &rest initargs)
  (declare (ignore initargs))
  (find-class 'egcl-mop:standard-effective-slot-definition))

;;; Whether SUPERCLASS may be a direct superclass of CLASS. By default, T
;;; may; otherwise the two must have the same metaclass, or be standard
;;; and funcallable standard classes.
(defgeneric egcl-mop:validate-superclass (class superclass))
(defmethod egcl-mop:validate-superclass ((class class) (superclass class))
  (let ((a (class-of class)) (b (class-of superclass)))
    (or (eq superclass (find-class t))
        (eq a b)
        (and (member (class-name a) '(standard-class egcl-ext:funcallable-standard-class))
             (member (class-name b) '(standard-class egcl-ext:funcallable-standard-class))))))

;;; Slot access for instances of a class whose metaclass is a user class
;;; (AMOP 5.5): SLOT-VALUE, (SETF SLOT-VALUE), SLOT-BOUNDP and
;;; SLOT-MAKUNBOUND call these with the effective slot definition.
(defgeneric egcl-mop:slot-value-using-class (class object slot))
(defmethod egcl-mop:slot-value-using-class ((class standard-class) object slot)
  (egcl-mop::standard-slot-value object slot))

(defgeneric (setf egcl-mop:slot-value-using-class) (value class object slot))
(defmethod (setf egcl-mop:slot-value-using-class) (value (class standard-class) object slot)
  (egcl-mop::standard-write-slot value object slot))

(defgeneric egcl-mop:slot-boundp-using-class (class object slot))
(defmethod egcl-mop:slot-boundp-using-class ((class standard-class) object slot)
  (egcl-mop::standard-slot-boundp object slot))

(defgeneric egcl-mop:slot-makunbound-using-class (class object slot))
(defmethod egcl-mop:slot-makunbound-using-class ((class standard-class) object slot)
  (egcl-mop::standard-slot-makunbound object slot))

;;; Finalization's customization points (AMOP 5.5). For a class whose
;;; metaclass is a user class, CLASS-SLOTS comes from COMPUTE-SLOTS and
;;; MAKE-INSTANCE's defaults from COMPUTE-DEFAULT-INITARGS. The instance
;;; layout is still the one DEFCLASS computed.
(defgeneric egcl-mop:compute-slots (class))
(defmethod egcl-mop:compute-slots ((class standard-class))
  (egcl-mop::standard-compute-slots class))

(defgeneric egcl-mop:compute-effective-slot-definition (class name direct-slot-definitions))
(defmethod egcl-mop:compute-effective-slot-definition ((class standard-class) name direct-slots)
  (egcl-mop::standard-effective-slot class name direct-slots))

(defgeneric egcl-mop:compute-default-initargs (class))
(defmethod egcl-mop:compute-default-initargs ((class standard-class))
  (egcl-mop::standard-compute-default-initargs class))

;;; Readers AMOP 5.5 makes generic, so a metaclass or slot-definition
;;; class can specialize them. Their standard methods are the MOP
;;; library's.
(defgeneric egcl-mop:compute-class-precedence-list (class))
(defmethod egcl-mop:compute-class-precedence-list ((class class))
  (egcl-mop::standard-compute-class-precedence-list class))

(defgeneric egcl-mop:class-prototype (class))
(defmethod egcl-mop:class-prototype ((class class))
  (egcl-mop::standard-class-prototype class))

(defgeneric egcl-mop:class-default-initargs (class))
(defmethod egcl-mop:class-default-initargs ((class class))
  (egcl-mop::standard-class-default-initargs class))

(defgeneric egcl-mop:class-direct-default-initargs (class))
(defmethod egcl-mop:class-direct-default-initargs ((class class))
  (egcl-mop::standard-class-direct-default-initargs class))

(defgeneric egcl-mop:slot-definition-initfunction (slot))
(defmethod egcl-mop:slot-definition-initfunction ((slot egcl-mop:slot-definition))
  (egcl-mop::standard-slot-definition-initfunction slot))

(defgeneric egcl-mop:slot-definition-location (slot))
(defmethod egcl-mop:slot-definition-location ((slot egcl-mop:slot-definition))
  (egcl-mop::standard-slot-definition-location slot))
