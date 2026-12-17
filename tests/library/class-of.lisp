;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; CLASS-OF and TYPE-OF for packages, random states, arrays of any rank
;;; and DEFSTRUCT instances, whose classes are STRUCTURE-CLASSes.
(class-name (class-of (find-package :cl)))
(class-name (class-of (make-random-state)))
(type-of (make-random-state))
(type-of (find-package :cl))
(mapcar (lambda (dims) (subtypep (class-name (class-of (make-array dims))) 'array)) '(() (2 2) (2 2 2)))
(defstruct class-of-base a)
(defstruct (class-of-derived (:include class-of-base)) b)
(class-name (class-of (make-class-of-derived)))
(class-name (class-of (class-of (make-class-of-derived))))
(eq (class-of (make-class-of-derived)) (find-class 'class-of-derived))
(list (typep (make-class-of-derived) 'structure-object) (typep 3 'structure-object)
      (subtypep 'class-of-derived 'class-of-base))
(progn (defgeneric class-of-kind (x))
       (defmethod class-of-kind ((x structure-object)) :structure)
       (defmethod class-of-kind ((x class-of-base)) :base)
       (defmethod class-of-kind ((x t)) :other)
       t)
(list (class-of-kind (make-class-of-derived)) (class-of-kind (make-class-of-base)) (class-of-kind 3))
