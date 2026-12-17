;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap class identities. The host supplies the translation from
;;; syntax names to target symbols. Native calls use identity translation.
(defstruct (%meta (:constructor %new-meta (name)) (:copier nil))
  name metaclass parents precedence direct-slots slots shared (field-count 0) defaults pending waiters
  ;; The class's own slots, as an instance of a user metaclass, and the
  ;; DEFCLASS options that metaclass was given.
  fields options)

(defstruct (%instance (:constructor %new-instance (class fields)) (:copier nil))
  class fields)

(defun %make-class-table (translate)
  (let ((table (make-hash-table :test 'eq))
        (specs '((standard-class standard-class class)
                 (built-in-class standard-class class)
                 (structure-class standard-class class)
                 (structure-object structure-class t)
                 (class standard-class standard-object)
                 (standard-object standard-class t)
                 (method standard-class standard-object)
                 (standard-method standard-class method)
                 (generic-function standard-class function standard-object)
                 (standard-generic-function standard-class generic-function)
                 (t built-in-class)
                 (symbol built-in-class t)
                 (sequence built-in-class t)
                 (list built-in-class sequence)
                 (null built-in-class symbol list)
                 (cons built-in-class list)
                 (array built-in-class t)
                 (vector built-in-class array sequence)
                 (string built-in-class vector)
                 (bit-vector built-in-class vector)
                 (character built-in-class t)
                 (number built-in-class t)
                 (real built-in-class number)
                 (complex built-in-class number)
                 (rational built-in-class real)
                 (ratio built-in-class rational)
                 (integer built-in-class rational)
                 (float built-in-class real)
                 (single-float built-in-class float)
                 (double-float built-in-class float)
                 (package built-in-class t)
                 (hash-table built-in-class t)
                 (readtable built-in-class t)
                 (pathname built-in-class t)
                 (logical-pathname built-in-class pathname)
                 (random-state built-in-class t)
                 (restart built-in-class t)
                 (stream built-in-class t)
                 (file-stream built-in-class stream)
                 (string-stream built-in-class stream)
                 (synonym-stream built-in-class stream)
                 (two-way-stream built-in-class stream)
                 (echo-stream built-in-class stream)
                 (broadcast-stream built-in-class stream)
                 (concatenated-stream built-in-class stream)
                 (function built-in-class t))))
    ;; STANDARD-CLASS is its own metaclass. Allocate every identity
    ;; before resolving that cycle or any forward superclass reference.
    (dolist (spec specs)
      (let ((name (funcall translate (car spec))))
        (setf (gethash name table) (%new-meta name))))
    (flet ((resolve (name)
             (or (gethash (funcall translate name) table)
                 (error "Missing bootstrap class ~S" name))))
      (dolist (spec specs)
        (let ((meta (resolve (car spec))))
          (setf (%meta-metaclass meta) (resolve (second spec))
                (%meta-parents meta) (mapcar #'resolve (cddr spec))))))
    table))

(defun %inherits-name (meta name)
  (or (eq (%meta-name meta) name)
      (dolist (parent (%meta-parents meta))
        (when (%inherits-name parent name) (return t)))))

(defun %subclass-p (child parent)
  (or (eq child parent)
      (dolist (direct (%meta-parents child))
        (when (%subclass-p direct parent) (return t)))))

(defun %class-instance-p (object name)
  #+egcl
  (when (functionp object)
    (when (eq name 'function) (return-from %class-instance-p t))
    (setq object (%instance-storage object)))
  (cond ((%instance-p object) (%inherits-name (%instance-class object) name))
        #+egcl
        ((%condition-p object) (not (null (member name (%condition-classes object)))))
        ((%meta-p object) (%inherits-name (%meta-metaclass object) name))
        #+egcl
        ;; Its class may be a subclass, from :GENERIC-FUNCTION-CLASS.
        ((and (functionp object) (%generic-state object))
         (%inherits-name (%class-of object) name))
        ;; A DEFSTRUCT instance, once its STRUCTURE-CLASS exists.
        #+egcl
        ((%structure-lineage object) (not (null (member name (%structure-lineage object)))))))

(defun %class-name (class) (%meta-name class))

(defun %lookup-class (table name errorp)
  (or (gethash name table) (when errorp (error "No class named ~S" name))))

;;; Direct slot rows contain the name, initarg aliases and an optional
;;; zero-argument initializer and a shared flag. The most specific
;;; direct slot selects storage. Only its defining class owns the cell.
(defun %install-class (table metaclass name bases order slots &optional defaults)
  (let* ((existing (gethash name table))
         (pending (and existing (%meta-pending existing)))
         (old (unless pending existing))
         (class (if pending existing (%new-meta name)))
         (effective nil))
    ;; Reload a compatible definition without invalidating instances,
    ;; specializers or shared cells. Bootstrap classes have no precedence.
    (when old
      (unless (and (%meta-precedence old)
                   (eq (%meta-metaclass old) (%lookup-class table metaclass t))
                   (equal bases (mapcar #'%meta-name (%meta-parents old)))
                   (equal order (%meta-precedence old))
                   (= (length slots) (length (%meta-direct-slots old)))
                   (every (lambda (a b)
                            (and (eq (first a) (first b))
                                 (equal (second a) (second b))
                                 (eq (fourth a) (fourth b))))
                          slots (%meta-direct-slots old)))
        (error "Incompatible class redefinition: ~S" name)))
    (setf (%meta-metaclass class) (%lookup-class table metaclass t)
          (%meta-parents class) (mapcar (lambda (base) (%lookup-class table base t)) bases)
          (%meta-precedence class) order
          (%meta-direct-slots class) slots
          (%meta-defaults class) defaults)
    (dolist (base order)
      (dolist (slot (if (eq base name) slots
                        (%meta-direct-slots (%lookup-class table base t))))
        (let ((row (assoc (car slot) effective)))
          (unless row
            (let ((cell (when (fourth slot)
                          (if (eq base name)
                              (vector (car slot) '%unbound)
                              (fourth (assoc (car slot) (%meta-slots (%lookup-class table base t))))))))
              (setf row (list (car slot) nil nil cell))
              (if cell
                  (setf (%meta-shared class) (cons row (%meta-shared class)))
                  (setf (%meta-field-count class) (+ 2 (%meta-field-count class))))
              (push row effective)))
          (setf (car (cdr row)) (append (second row) (second slot)))
          (unless (third row) (setf (car (cddr row)) (third slot))))))
    (when old
      (setf (%meta-direct-slots old) slots
            (%meta-defaults old) defaults)
      (dolist (row effective)
        (setf (car (cddr (assoc (car row) (%meta-slots old)))) (third row)))
      (return-from %install-class old))
    ;; Merge inherited initforms before evaluating each new shared
    ;; slot once. An inherited cell can already be explicitly unbound.
    (dolist (slot slots)
      (when (fourth slot)
        (let ((row (assoc (car slot) effective)))
          (when (third row)
            (setf (svref (fourth row) 1) (funcall (third row)))))))
    (setf (%meta-pending class) nil
          (%meta-slots class) (nreverse effective)
          (gethash name table) class)))

(defun %slot-fields (object name)
  #+egcl (when (functionp object) (setq object (%instance-storage object)))
  (cond ((%instance-p object)
         (let ((shared (%meta-shared (%instance-class object))))
           (or (and shared (fourth (assoc name shared))) (%instance-fields object))))
        ;; A class holds the slots its metaclass defines.
        ((and (%meta-p object) (%meta-fields object))
         (let ((shared (%meta-shared (%meta-metaclass object))))
           (or (and shared (fourth (assoc name shared))) (%meta-fields object))))
        (t #+egcl (%condition-fields object)
           #-egcl (error "Expected a target instance"))))

(defun %slot-offset (fields name)
  (loop for i from 0 below (length fields) by 2
        when (eq (svref fields i) name) return (1+ i)))

#+egcl
(defun %structure-slot (object name required)
  (let ((row (%structure-row object)))
    (when row
      (or (assoc name (fifth row))
          (when required (error "Missing structure slot ~S" name))))))

(defun %slot-exists-p (object name)
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (return-from %slot-exists-p (not (null (%structure-slot object name nil)))))
  (not (null (%slot-offset (%slot-fields object name) name))))

(defun %required-offset (fields name)
  (or (%slot-offset fields name) (error "Missing slot ~S" name)))

;;; An instance of a class whose metaclass is a user class: its slots are
;;; reached through SLOT-VALUE-USING-CLASS and kin (AMOP 5.5), so the
;;; metaclass can specialize them. Returns the class and the effective
;;; slot definition, or NIL for every other object.
(defun %mop-slot-access (object name)
  #+egcl
  (let ((class (and (%instance-p object) (%instance-class object))))
    (when (and class (fboundp 'egcl-mop:slot-value-using-class))
      (let ((slotd (%mop-effective-slot class name)))
        (when slotd (values class slotd)))))
  #-egcl (declare (ignore object name)))

;;; The slot functions' fast path: an instance whose class has no class
;;; slots and no user metaclass has an empty %META-SHARED, so its fields
;;; are read directly. Otherwise %META-SHARED holds class slot cells and,
;;; first, the %MOP-PROTOCOL row of a user metaclass, whose instances
;;; are reached through SLOT-VALUE-USING-CLASS and kin (AMOP 5.5).
(defun %protocol-class-p (shared)
  (eq (car (car shared)) '%mop-protocol))

(defun %slot-boundp (object name)
  #+egcl
  (when (%instance-p object)
    (let ((shared (%meta-shared (%instance-class object))))
      (when (and shared (%protocol-class-p shared))
        (multiple-value-bind (class slotd) (%mop-slot-access object name)
          (when class
            (return-from %slot-boundp
              (funcall 'egcl-mop:slot-boundp-using-class class object slotd)))))))
  (%raw-slot-boundp object name))

(defun %raw-slot-boundp (object name)
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (when (%structure-slot object name t) (return-from %raw-slot-boundp t)))
  (let ((fields (%slot-fields object name)))
    (not (eq (svref fields (%required-offset fields name)) '%unbound))))

(defun %slot-value (object name)
  #+egcl
  (when (%instance-p object)
    (let ((shared (%meta-shared (%instance-class object))))
      (unless shared
        (let* ((fields (%instance-fields object))
               (value (svref fields (%required-offset fields name))))
          (return-from %slot-value
            (if (eq value '%unbound)
                (values (slot-unbound (class-of object) object name))
                value))))
      (when (%protocol-class-p shared)
        (multiple-value-bind (class slotd) (%mop-slot-access object name)
          (when class
            (return-from %slot-value
              (funcall 'egcl-mop:slot-value-using-class class object slotd)))))))
  (%raw-slot-value object name))

(defun %raw-slot-value (object name)
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (let ((slot (%structure-slot object name t)))
      (when slot (return-from %raw-slot-value (funcall (second slot) object)))))
  (let* ((fields (%slot-fields object name))
         (value (svref fields (%required-offset fields name))))
    (if (eq value '%unbound)
        (values (slot-unbound (class-of object) object name))
        value)))

(defun %write-slot (object name value)
  #+egcl
  (when (%instance-p object)
    (let ((shared (%meta-shared (%instance-class object))))
      (unless shared
        (let ((fields (%instance-fields object)))
          (return-from %write-slot (setf (svref fields (%required-offset fields name)) value))))
      (when (%protocol-class-p shared)
        (multiple-value-bind (class slotd) (%mop-slot-access object name)
          (when class
            (return-from %write-slot
              (funcall (fdefinition '(setf egcl-mop:slot-value-using-class))
                       value class object slotd)))))))
  (%raw-write-slot object name value))

(defun %raw-write-slot (object name value)
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (let ((slot (%structure-slot object name t)))
      (when slot
        (unless (third slot) (error "Read-only structure slot ~S" name))
        (return-from %raw-write-slot (funcall (fdefinition (third slot)) value object)))))
  (let ((fields (%slot-fields object name)))
    (setf (svref fields (%required-offset fields name)) value)))

(defun %slot-makunbound (object name)
  #+egcl
  (when (and (%instance-p object) (%meta-shared (%instance-class object))
             (%protocol-class-p (%meta-shared (%instance-class object))))
    (multiple-value-bind (class slotd) (%mop-slot-access object name)
      (when class
        (funcall 'egcl-mop:slot-makunbound-using-class class object slotd)
        (return-from %slot-makunbound object))))
  (%raw-slot-makunbound object name))

(defun %raw-slot-makunbound (object name)
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (when (%structure-slot object name t) (error "Cannot unbind structure slot ~S" name)))
  (%raw-write-slot object name '%unbound)
  object)

(defun %check-initargs (slots args &optional methods)
  (let ((unknown nil) (allow nil))
    (loop for tail on args by #'cddr do
      (unless (cdr tail) (error "Missing initarg value"))
      (when (and (eq (car tail) :allow-other-keys) (not allow)) (setf allow (cdr tail)))
      (unless (or (eq (car tail) :allow-other-keys)
                  (some (lambda (slot) (member (car tail) (second slot))) slots)
                  (some (lambda (method) (member (car tail) (third (fourth method)))) methods))
        (setf unknown tail)))
    (when (and unknown (not (car allow)))
      (dolist (method methods)
        (when (eq (second (fourth method)) :allow)
          (return-from %check-initargs nil)))
      (error "Unknown initarg ~S" (car unknown)))))

(defun %initialize-fields (class args previous &optional allocate-only)
  (unless (%meta-precedence class) (error "Not a user class"))
  (let ((slots (%meta-slots class))
        (fields (make-array (%meta-field-count class)))
        (i 0))
    (%check-initargs slots args)
    (dolist (slot slots)
      (let* ((name (car slot))
             (shared (fourth slot))
             (init (third slot))
             (supplied (loop for tail on args by #'cddr
                             when (member (car tail) (second slot)) return (cdr tail))))
        (if shared
            (when supplied (setf (svref shared 1) (car supplied)))
            (let* ((old (and previous (%slot-fields previous name)))
                   (offset (and old (%slot-offset old name))))
              ;; An existing slot can be explicitly unbound. Only new
              ;; local slots evaluate an initform during class change.
              (setf (svref fields i) name
                    (svref fields (1+ i)) (cond (supplied (car supplied))
                                               (offset (svref old offset))
                                               ((and init (not allocate-only)) (funcall init))
                                               (t '%unbound)))
              (incf i 2)))))
    fields))

(defun %defaulted-initargs (table class args)
  ;; A user metaclass computes its classes' defaults (AMOP).
  #+egcl
  (when (and (%meta-shared class) (%protocol-class-p (%meta-shared class))
             (fboundp 'egcl-mop:compute-default-initargs))
    (return-from %defaulted-initargs (%protocol-default-initargs class args)))
  ;; Walk the current definitions in precedence order, so redefining
  ;; a superclass also updates defaults for existing subclasses.
  (let ((missing nil))
    (dolist (name (%meta-precedence class))
      (dolist (row (%meta-defaults (%lookup-class table name t)))
        (unless (or (assoc (car row) missing)
                    (loop for tail on args by #'cddr thereis (eq (car tail) (car row))))
          (push row missing))))
    (if missing
        (append args (loop for row in (nreverse missing)
                           append (list (car row) (funcall (cdr row)))))
        args)))

(defun %instantiate (table class args)
  (%new-instance class (%initialize-fields class (%defaulted-initargs table class args) nil)))

(defun %change-instance-class (object class args)
  (unless (%instance-p object) (error "Expected a standard instance"))
  (let ((fields (%initialize-fields class args object)))
    (setf (%instance-class object) class
          (%instance-fields object) fields))
  object)

(defun %reinitialize-fields (object args)
  (unless (%instance-p object) (error "Expected a standard instance"))
  (let ((slots (%meta-slots (%instance-class object))))
    (dolist (slot slots)
      (loop for tail on args by #'cddr
            when (member (car tail) (second slot))
            do (%write-slot object (car slot) (second tail)) (return))))
  object)
