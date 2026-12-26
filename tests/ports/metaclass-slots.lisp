;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A class metaobject's state as slots of CLASS (eg2-8hyo), as inspectors
;;; and closer-mop's ports see it, beyond what tests/library/mop-readers.lisp
;;; can compare with SBCL: the computed slots cannot be written, a
;;; finalized-only one is unbound until then, and a user metaclass keeps
;;; its own slots after them.
(defclass ms-meta (standard-class) ((tag :initform :x :accessor ms-tag)))
(defmethod egcl-mop:validate-superclass ((c ms-meta) (s standard-class)) t)
(defclass ms-thing () ((a)) (:metaclass ms-meta))
(defclass ms-later (ms-not-yet) ())

(defun ms-slot (class reader-value)
  "The name of the slot of CLASS whose value is READER-VALUE."
  (egcl-mop:slot-definition-name
   (find-if (lambda (s)
              (and (slot-boundp class (egcl-mop:slot-definition-name s))
                   (equal reader-value (slot-value class (egcl-mop:slot-definition-name s)))))
            (egcl-mop:class-slots (class-of class)))))

(let* ((class (find-class 'ms-thing))
       (name (ms-slot class 'ms-thing))
       (precedence (ms-slot class (egcl-mop:class-precedence-list class)))
       (metaclass-slots (egcl-mop:class-slots (find-class 'ms-meta))))
  ;; Every reader AMOP 5.3.1 names is there, and the metaclass's own slot last.
  (assert (= 11 (length metaclass-slots)))
  (assert (eq 'tag (egcl-mop:slot-definition-name (car (last metaclass-slots)))))
  (assert (equal (egcl-mop:class-direct-superclasses class)
                 (slot-value class (ms-slot class (egcl-mop:class-direct-superclasses class)))))
  (assert (eq :x (ms-tag class)))
  (setf (ms-tag class) :y)
  (assert (eq :y (ms-tag class)))
  (assert (eq 'ms-thing (slot-value class name)))
  (assert (null (symbol-package name)))
  (assert (handler-case (progn (setf (slot-value class name) 'other) nil) (error () t)))
  (assert (handler-case (progn (slot-makunbound class name) nil) (error () t)))
  (assert (eq 'ms-thing (class-name class)))
  ;; A forward-referenced class has no precedence list yet.
  (let ((later (find-class 'ms-later)))
    (assert (not (slot-boundp later precedence)))
    (assert (slot-boundp later name))
    (assert (handler-case (progn (slot-value later precedence) nil) (unbound-slot () t)))))

;; Classes that are not metaclasses have none of them.
(assert (null (egcl-mop:class-slots (find-class 'integer))))
(assert (null (egcl-mop:class-direct-slots (find-class 'standard-class))))
(assert (= 10 (length (egcl-mop:class-direct-slots (find-class 'class)))))
(format t "METACLASS-SLOTS-PASS~%")
