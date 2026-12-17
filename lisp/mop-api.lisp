;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The metaobject protocol's introspection readers (AMOP, Chapter 6),
;;; exported from EGCL-MOP. A class is a %META; its slot definitions and
;;; EQL specializers are instances of the AMOP metaobject classes, whose
;;; fields hold what the readers return. Each class keeps the same slot
;;; definition objects until it is redefined.

(defvar *%slot-definitions* nil)
(defvar *%eql-specializers* nil)

(defun %mop-class (class)
  (unless (%meta-p class) (error 'type-error :datum class :expected-type 'class))
  class)

(defun %mop-table (symbol)
  (or (%read-cell symbol nil)
      (setf (symbol-value symbol) (make-hash-table :test 'eq))))

;;; What the MOP remembers about a class: #(DIRECT-SLOTS EFFECTIVE-SLOTS
;;; PROTOTYPE), each slot entry (SOURCE-LIST . OBJECTS).
(defun %class-memory (class)
  (let ((table (%mop-table '*%slot-definitions*)))
    (or (gethash class table)
        (setf (gethash class table) (vector nil nil nil)))))

(defun %mop-instance (name fields)
  (%new-instance (find-class name) fields))

;;; The class precedence list (CLHS 4.3.5). User classes record theirs;
;;; the bootstrap classes are ordered from their direct superclasses.
(defun %class-precedence-list (class)
  (%mop-class class)
  (let ((names (%meta-precedence class)))
    (if names
        (mapcar (lambda (name) (find-class name)) names)
        (%compute-precedence class))))

(defun %compute-precedence (class)
  ;; Collect every superclass with the local precedence pairs, then
  ;; repeatedly take a class no remaining class must precede; among
  ;; several, the one that is a direct superclass of the latest output.
  (let ((all nil) (pairs nil) (out nil) (queue (list class)))
    (loop while queue do
      (let ((c (pop queue)))
        (unless (member c all)
          (push c all)
          (let ((prev c))
            (dolist (p (%meta-parents c))
              (push (cons prev p) pairs)
              (setf prev p)
              (setf queue (append queue (list p))))))))
    (loop while all do
      (let* ((free (remove-if (lambda (c) (find c pairs :key #'cdr)) all))
             (next (car free)))
        (when (cdr free)
          (let ((done out) (hit nil))
            (loop while (and done (not hit)) do
              (setf hit (find-if (lambda (c) (member c (%meta-parents (car done)))) free)
                    done (cdr done)))
            (when hit (setf next hit))))
        (unless next (error "Inconsistent class precedence for ~S" (%meta-name class)))
        (push next out)
        (setf all (remove next all)
              pairs (remove-if (lambda (pair) (eq (car pair) next)) pairs))))
    (nreverse out)))

(defun %class-direct-superclasses (class)
  (copy-list (%meta-parents (%mop-class class))))

(defun %class-direct-subclasses (class)
  (%mop-class class)
  (let ((out nil))
    (maphash (lambda (name c)
               (when (and (eq name (%meta-name c)) (member class (%meta-parents c)))
                 (push c out)))
             (%classes-table))
    out))

(defun %class-finalized-p (class)
  (not (%meta-pending (%mop-class class))))

(defun %finalize-inheritance (class)
  (when (%meta-pending (%mop-class class))
    (error "~S has a forward-referenced superclass" (%meta-name class)))
  (values))

(defun %class-prototype (class)
  (%mop-class class)
  (let ((memory (%class-memory class)))
    (or (svref memory 2)
        (setf (svref memory 2) (allocate-instance class)))))

;;; Default initargs as AMOP canonicalizes them: (INITARG FORM FUNCTION).
;;; The form is not kept; the function computes the value.
(defun %class-direct-default-initargs (class)
  (mapcar (lambda (row) (list (car row) nil (cdr row)))
          (%meta-defaults (%mop-class class))))

(defun %class-default-initargs (class)
  (let ((out nil))
    (dolist (c (%class-precedence-list class) (nreverse out))
      (dolist (row (and (%meta-p c) (%meta-defaults c)))
        (unless (assoc (car row) out)
          (push (list (car row) nil (cdr row)) out))))))

;;; Slot definition fields: name initargs initform initfunction type
;;; allocation readers writers location documentation.
(defun %slot-definition (kind name initargs initfunction info location)
  (%mop-instance kind (vector name initargs (getf info :initform) initfunction
                              (getf info :type t) (getf info :allocation :instance)
                              (getf info :readers) (getf info :writers) location
                              (getf info :documentation))))

(defun %slot-definition-field (slot index)
  (unless (%class-instance-p slot 'egcl-mop:slot-definition)
    (error 'type-error :datum slot :expected-type 'egcl-mop:slot-definition))
  (svref (%instance-fields slot) index))

(defun %slot-definition-name (slot) (%slot-definition-field slot 0))
(defun %slot-definition-initargs (slot) (%slot-definition-field slot 1))
(defun %slot-definition-initform (slot) (%slot-definition-field slot 2))
(defun %slot-definition-initfunction (slot) (%slot-definition-field slot 3))
(defun %slot-definition-type (slot) (%slot-definition-field slot 4))
(defun %slot-definition-allocation (slot) (%slot-definition-field slot 5))
(defun %slot-definition-readers (slot) (%slot-definition-field slot 6))
(defun %slot-definition-writers (slot) (%slot-definition-field slot 7))
(defun %slot-definition-location (slot) (%slot-definition-field slot 8))

;;; The objects for CLASS's current direct or effective slots, made once
;;; per slot list: a redefined class has a new list and gets new objects.
(defun %cached-slots (class index source build)
  (let* ((memory (%class-memory class))
         (entry (svref memory index)))
    (if (and entry (eq (car entry) source))
        (cdr entry)
        (let ((objects (funcall build)))
          (setf (svref memory index) (cons source objects))
          objects))))

(defun %class-direct-slots (class)
  (%mop-class class)
  (let ((slots (%meta-direct-slots class)))
    (copy-list
     (%cached-slots class 0 slots
                    (lambda ()
                      (mapcar (lambda (slot)
                                (%slot-definition 'egcl-mop:standard-direct-slot-definition
                                                  (first slot) (second slot) (third slot)
                                                  (or (fifth slot)
                                                      (list :allocation (if (fourth slot) :class :instance)))
                                                  nil))
                              slots))))))

(defun %class-slots (class)
  (%mop-class class)
  (when (%meta-pending class)
    (error "~S is not finalized" (%meta-name class)))
  (let ((slots (%meta-slots class)))
    (copy-list
     (%cached-slots class 1 slots
                    (lambda ()
                      (let ((index 0))
                        (mapcar (lambda (row)
                                  (let ((info (%effective-slot-info class (first row))))
                                    (%slot-definition
                                     'egcl-mop:standard-effective-slot-definition
                                     (first row) (second row) (third row)
                                     (list :initform (getf info :initform)
                                           :type (getf info :type t)
                                           :allocation (if (fourth row) :class :instance)
                                           :documentation (getf info :documentation))
                                     (if (fourth row)
                                         (fourth row)
                                         (prog1 index (setf index (+ index 1)))))))
                                slots)))))))

;;; The initform and documentation of the most specific direct slot that
;;; has one, and the type of the most specific slot that names one.
(defun %effective-slot-info (class name)
  (let ((initform nil) (have-initform nil) (type nil) (documentation nil))
    (dolist (c (%class-precedence-list class))
      (when (%meta-p c)
        (let ((slot (assoc name (%meta-direct-slots c))))
          (when slot
            (let ((info (fifth slot)))
              (when (and (not have-initform) (third slot))
                (setf initform (getf info :initform) have-initform t))
              ;; T is what an unspecified :TYPE reports; it constrains nothing.
              (when (and (null type) (getf info :type) (not (eq (getf info :type) t)))
                (setf type (getf info :type)))
              (unless documentation (setf documentation (getf info :documentation))))))))
    (list :initform initform :type (or type t) :documentation documentation)))

;;; EQL specializers: one per object, compared with EQL.
(defun %intern-eql-specializer (object)
  (let ((table (%read-cell '*%eql-specializers* nil)))
    (unless table
      (setf table (make-hash-table :test 'eql) *%eql-specializers* table))
    (or (gethash object table)
        (setf (gethash object table) (%mop-instance 'egcl-mop:eql-specializer (vector object))))))

(defun %eql-specializer-object (specializer)
  (unless (%class-instance-p specializer 'egcl-mop:eql-specializer)
    (error 'type-error :datum specializer :expected-type 'egcl-mop:eql-specializer))
  (svref (%instance-fields specializer) 0))
