;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; The first part of the MOP's protocol (GitHub #762): methods specialized
;;; on metaclasses apply to classes, the slot definition classes can be
;;; subclassed and instantiated, ENSURE-CLASS and
;;; COMPUTE-CLASS-PRECEDENCE-LIST. Compared with SB-MOP.
#+sbcl (progn (defpackage :egcl-mop (:use) (:import-from :sb-mop #:ensure-class #:compute-class-precedence-list #:class-direct-slots #:class-precedence-list #:finalize-inheritance #:standard-direct-slot-definition #:direct-slot-definition #:slot-definition-name #:slot-definition-initargs #:slot-definition-initform #:slot-definition-readers #:slot-definition-type #:slot-definition-allocation) (:export #:ensure-class #:compute-class-precedence-list #:class-direct-slots #:class-precedence-list #:finalize-inheritance #:standard-direct-slot-definition #:direct-slot-definition #:slot-definition-name #:slot-definition-initargs #:slot-definition-initform #:slot-definition-readers #:slot-definition-type #:slot-definition-allocation)) t)
#-sbcl t
(progn (defclass mp-a () ((x :initarg :x :initform 1))) (defclass mp-b (mp-a) ())
       (defclass mp-c (mp-a) ()) (defclass mp-d (mp-b mp-c) ()) t)
(progn (defmethod mp-kind ((c standard-class)) :standard-class)
       (defmethod mp-kind ((c class)) :class)
       (defmethod mp-kind ((c t)) :other) t)
(list (mp-kind (find-class 'mp-a)) (mp-kind (find-class 'integer)) (mp-kind 3)
      (mp-kind (find-class 'standard-object)))
(progn (defclass mp-slot (egcl-mop:standard-direct-slot-definition)
         ((unit :initarg :unit :reader mp-slot-unit))) t)
(let ((s (make-instance 'mp-slot :name 'width :initargs '(:width) :unit :mm :readers '(width))))
  (list (egcl-mop:slot-definition-name s) (egcl-mop:slot-definition-initargs s) (mp-slot-unit s)
        (egcl-mop:slot-definition-readers s) (egcl-mop:slot-definition-type s)
        (egcl-mop:slot-definition-allocation s) (typep s 'egcl-mop:direct-slot-definition)))
(progn (egcl-mop:ensure-class 'mp-e :direct-superclasses (list (find-class 'mp-a))
         :direct-slots (list (list :name 'y :initargs '(:y) :initform '(+ 1 2)
                                   :initfunction (lambda () 3)))
         :direct-default-initargs (list (list :x '10 (lambda () 10))))
       (egcl-mop:finalize-inheritance (find-class 'mp-e))
       t)
(let ((o (make-instance 'mp-e)))
  (list (slot-value o 'x) (slot-value o 'y) (slot-value (make-instance 'mp-e :y 7) 'y)
        (mapcar #'egcl-mop:slot-definition-initform (egcl-mop:class-direct-slots (find-class 'mp-e)))))
(progn (egcl-mop:finalize-inheritance (find-class 'mp-d)) t)
(defun mp-names (classes)
  ;; Leave out classes an implementation adds (SBCL's SLOT-OBJECT).
  (remove-if-not (lambda (n) (eq (symbol-package n) (symbol-package 'mp-a)))
                 (mapcar #'class-name classes)))
(list (mp-names (egcl-mop:compute-class-precedence-list (find-class 'mp-d)))
      (mp-names (egcl-mop:compute-class-precedence-list (find-class 'mp-e)))
      (equal (egcl-mop:compute-class-precedence-list (find-class 'mp-d))
             (egcl-mop:class-precedence-list (find-class 'mp-d))))
