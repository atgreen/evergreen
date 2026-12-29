;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The metaobject protocol's introspection readers (AMOP, Chapter 6),
;;; exported from EGCL-MOP. A class is a %META; its slot definitions and
;;; EQL specializers are instances of the AMOP metaobject classes, whose
;;; fields hold what the readers return. Each class keeps the same slot
;;; definition objects until it is redefined.

(defvar *%slot-definitions* nil)
(defvar *%eql-specializers* nil)
(defvar *%combination-objects* nil)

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
  (or (%precedence-classes (%classes-table) class)
      (%compute-precedence class)))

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

(defun %standard-class-prototype (class)
  (%mop-class class)
  (let ((memory (%class-memory class)))
    (or (svref memory 2)
        (setf (svref memory 2) (allocate-instance class)))))

;;; Default initargs as AMOP canonicalizes them: (INITARG FORM FUNCTION).
;;; The form is not kept; the function computes the value.
(defun %standard-class-direct-default-initargs (class)
  (mapcar (lambda (row) (list (car row) nil (cdr row)))
          (%meta-defaults (%mop-class class))))

(defun %standard-class-default-initargs (class)
  (let ((out nil))
    (dolist (c (%class-precedence-list class) (nreverse out))
      (dolist (row (and (%meta-p c) (%meta-defaults c)))
        (unless (assoc (car row) out)
          (push (list (car row) nil (cdr row)) out))))))

;;; A slot definition: an instance of KIND made with AMOP's initargs. For
;;; a class whose metaclass is a user class, the metaclass's
;;; DIRECT-/EFFECTIVE-SLOT-DEFINITION-CLASS method picks the class, and the
;;; slot's extra DEFCLASS options are initargs too (AMOP 5.4.2).
(defun %slot-definition (kind name initargs initfunction info location &optional class)
  (let ((args (list :name name :initargs initargs :initform (getf info :initform)
                    :initfunction initfunction :type (getf info :type t)
                    :allocation (getf info :allocation :instance)
                    :documentation (getf info :documentation))))
    (if (eq kind 'egcl-mop:standard-direct-slot-definition)
        (setf args (list* :readers (getf info :readers) :writers (getf info :writers) args))
        (setf args (list* :location location args)))
    (setf args (append args (getf info :extra)))
    (if (and class (%user-metaclass-p (%meta-metaclass class)))
        (let ((chooser (if (eq kind 'egcl-mop:standard-direct-slot-definition)
                           'egcl-mop:direct-slot-definition-class
                           'egcl-mop:effective-slot-definition-class)))
          (apply #'make-instance
                 (if (fboundp chooser) (apply chooser class args) (find-class kind))
                 args))
        (%instantiate (%classes-table) (find-class kind) args))))

(defun %slot-definition-field (slot name)
  (unless (%class-instance-p slot 'egcl-mop:slot-definition)
    (error 'type-error :datum slot :expected-type 'egcl-mop:slot-definition))
  (if (slot-exists-p slot name) (slot-value slot name) nil))

(defun %slot-definition-name (slot) (%slot-definition-field slot 'name))
(defun %slot-definition-initargs (slot) (%slot-definition-field slot 'initargs))
(defun %slot-definition-initform (slot) (%slot-definition-field slot 'initform))
(defun %standard-slot-definition-initfunction (slot) (%slot-definition-field slot 'initfunction))
(defun %slot-definition-type (slot) (%slot-definition-field slot 'type))
(defun %slot-definition-allocation (slot) (%slot-definition-field slot 'allocation))
(defun %slot-definition-readers (slot) (%slot-definition-field slot 'readers))
(defun %slot-definition-writers (slot) (%slot-definition-field slot 'writers))
(defun %standard-slot-definition-location (slot) (%slot-definition-field slot 'location))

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
    (append
     (and (eq (%meta-name class) 'class) (eq (find-class 'class) class)
          (%class-state-definitions nil))
     (copy-list
      (%cached-slots class 0 slots
                    (lambda ()
                      (mapcar (lambda (slot)
                                (%slot-definition 'egcl-mop:standard-direct-slot-definition
                                                  (first slot) (second slot) (third slot)
                                                  (or (fifth slot)
                                                      (list :allocation (if (fourth slot) :class :instance)))
                                                  nil class))
                              slots)))))))

(defun %class-slots (class)
  (%mop-class class)
  (when (%meta-pending class)
    (error "~S is not finalized" (%meta-name class)))
  (let ((slots (%meta-slots class)))
    (append
     (and (%metaclass-p class) (%class-state-definitions t))
     (copy-list
      (%cached-slots class 1 slots
                    (lambda ()
                      ;; A user metaclass computes them (AMOP COMPUTE-SLOTS).
                      (if (and (%user-metaclass-p (%meta-metaclass class))
                               (fboundp 'egcl-mop:compute-slots))
                          (funcall 'egcl-mop:compute-slots class)
                          (%standard-compute-slots class t))))))))

;;; A class metaobject's state, seen as slots of CLASS (AMOP 5.3.1 lists
;;; what each reader answers). A class keeps that state in its %META, so
;;; these slots are computed: SLOT-VALUE on a class answers the reader's
;;; value, the slots that need a finalized class are unbound until then,
;;; and they cannot be written. Every metaclass inherits them, so
;;; CLASS-SLOTS of STANDARD-CLASS lists them as SBCL lists its own.
;;; They take no instance storage: a user metaclass's own slots keep
;;; their places, and COMPUTE-SLOTS does not see these.
(defparameter *%class-state-slots*
  ;; (NAME READER FINALIZED-ONLY)
  (list (list 'name (lambda (c) (%meta-name c)) nil)
        (list 'direct-superclasses #'%class-direct-superclasses nil)
        (list 'direct-subclasses #'%class-direct-subclasses nil)
        (list 'class-precedence-list #'%class-precedence-list t)
        (list 'direct-slots #'%class-direct-slots nil)
        (list 'slots #'%class-slots t)
        (list 'direct-default-initargs #'%standard-class-direct-default-initargs nil)
        (list 'default-initargs #'%standard-class-default-initargs t)
        (list 'finalized-p #'%class-finalized-p nil)
        (list 'documentation (lambda (c) (documentation c t)) nil)))

(defvar *%class-state-definitions* nil)

;;; The state slot row for NAME when OBJECT is a class, or NIL.
(defun %class-state-slot (object name)
  (and (%meta-p object) (assoc name *%class-state-slots*)))

;;; The value of OBJECT's state slot ROW, and whether it is bound.
(defun %class-state-value (object row)
  (if (and (third row) (%meta-pending object))
      (values nil nil)
      (values (funcall (second row) object) t)))

(defun %class-state-error (object name)
  (error "The ~S slot of ~S is computed from the class; it cannot be changed with SLOT-VALUE"
         name object))

;;; The direct (CLASS-DIRECT-SLOTS of CLASS) and effective definitions of
;;; the state slots, made once.
(defun %class-state-definitions (effective)
  (let ((pair (or *%class-state-definitions*
                  (setf *%class-state-definitions*
                        (cons (mapcar (lambda (row)
                                        (%slot-definition 'egcl-mop:standard-direct-slot-definition
                                                          (first row) nil nil nil nil))
                                      *%class-state-slots*)
                              (mapcar (lambda (row)
                                        (%slot-definition 'egcl-mop:standard-effective-slot-definition
                                                          (first row) nil nil nil nil))
                                      *%class-state-slots*))))))
    (copy-list (if effective (cdr pair) (car pair)))))

;;; Whether CLASS is a metaclass: CLASS is among its superclasses.
(defun %metaclass-p (class)
  (and (not (%meta-pending class))
       (member (find-class 'class) (%class-precedence-list class))
       t))

;;; The standard effective slot definitions, in layout order. With
;;; DIRECT, each is the standard one; otherwise each comes from
;;; COMPUTE-EFFECTIVE-SLOT-DEFINITION with the slot's direct definitions,
;;; most specific first.
(defun %standard-compute-slots (class &optional direct)
  (mapcar (lambda (row)
            (if (or direct (not (fboundp 'egcl-mop:compute-effective-slot-definition)))
                (%standard-effective-slot class (first row) nil)
                (funcall 'egcl-mop:compute-effective-slot-definition class (first row)
                         (%direct-slots-named class (first row)))))
          (%meta-slots class)))

(defun %direct-slots-named (class name)
  (let ((out nil))
    (dolist (c (%class-precedence-list class) (nreverse out))
      (when (%meta-p c)
        (let ((slot (find name (%class-direct-slots c) :key #'%slot-definition-name)))
          (when slot (push slot out)))))))

;;; The standard effective slot definition for NAME: what the class's
;;; layout holds, with the initform, type and documentation it inherits.
(defun %standard-effective-slot (class name direct-slots)
  (declare (ignore direct-slots))
  (let ((index 0))
    (dolist (row (%meta-slots class) (error "~S has no slot ~S" (%meta-name class) name))
      (when (eq (first row) name)
        (let ((info (%effective-slot-info class name)))
          (return (%slot-definition
                   'egcl-mop:standard-effective-slot-definition
                   name (second row) (third row)
                   (list :initform (getf info :initform)
                         :type (getf info :type t)
                         :allocation (if (fourth row) :class :instance)
                         :documentation (getf info :documentation))
                   (or (fourth row) index)
                   class))))
      (unless (fourth row) (setf index (+ index 1))))))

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

;;; Generic functions and methods (AMOP 5.4). A generic's methods are the
;;; method objects of its state's rows; the name and lambda list come
;;; from when it was defined.

(defun %mop-generic (gf)
  (or (and (functionp gf) (%generic-state gf))
      (error 'type-error :datum gf :expected-type 'generic-function)))

(defun %mop-method (method)
  (unless (%class-instance-p method 'standard-method)
    (error 'type-error :datum method :expected-type 'standard-method))
  method)

(defun %generic-function-methods (gf)
  (let ((out nil))
    (dolist (row (car (%mop-generic gf)) (nreverse out))
      (when (fifth row) (push (fifth row) out)))))

(defun %generic-function-name (gf)
  (%mop-generic gf)
  (let ((names (%read-cell '*generic-names* nil)))
    (and names (gethash gf names))))

(defun %generic-function-lambda-list (gf)
  (let* ((state (%mop-generic gf))
         (name (%generic-function-name gf))
         (table (%read-cell '*generic-lambda-lists* nil))
         (known (and name table (gethash name table))))
    ;; Without a recorded one, the required parameters are all that is known.
    (if known (copy-list known)
        (loop for i below (length (cddr state)) collect (intern (format nil "ARG~D" i))))))

(defun %generic-function-argument-precedence-order (gf)
  (let* ((state (%mop-generic gf))
         (required (loop for p in (%generic-function-lambda-list gf)
                         until (member p lambda-list-keywords) collect p)))
    (mapcar (lambda (i) (nth i required)) (cddr state))))

(defun %generic-function-declarations (gf)
  (copy-list (fifth (second (%mop-generic gf)))))

;;; Keep the metaobject distinct from the expander used by dispatch.
;;; Repeated lookups with the same options must agree by identity.
(defun %find-method-combination (gf name options)
  (%mop-generic gf)
  (unless (eq name 'standard) (%method-combination-expander name))
  (let* ((table (%mop-table '*%combination-objects*))
         (entries (gethash name table)))
    (or (cdr (assoc options entries :test #'equal))
        (let* ((key (copy-list options))
               (object (%mop-instance 'method-combination (vector name key))))
          (setf (gethash name table) (acons key object entries))
          object))))

(defun %generic-function-method-combination (gf)
  (let ((spec (fourth (second (%mop-generic gf)))))
    (cond ((consp spec) (%find-method-combination gf (second spec) (cddr spec)))
          (spec (%find-method-combination gf 'append (unless (eq spec :append) (list spec))))
          (t (%find-method-combination gf 'standard nil)))))

(defun %generic-function-method-class (gf)
  (find-class (or (seventh (second (%mop-generic gf))) 'standard-method)))

;;; A method's specializers as metaobjects: classes, or EQL specializers.
(defun %mop-specializer (spec)
  (if (consp spec) (%intern-eql-specializer (second spec)) (find-class spec)))

(defun %method-specializers (method)
  (mapcar #'%mop-specializer (svref (%method-fields (%mop-method method)) 2)))

(defun %method-lambda-list (method)
  (let* ((fields (%method-fields (%mop-method method)))
         (signature (svref fields 3)))
    ;; Bootstrap methods without a DEFMETHOD have only the generic's list.
    (or (copy-list (fifth signature))
        (let ((gf (%method-generic-function method)))
          (when gf (%generic-function-lambda-list gf))))))

(defun %method-callable (method)
  (cons :method (svref (%method-fields (%mop-method method)) 1)))

(defun %method-function (method)
  ;; Adapt the spread arguments once per method. The same CALL-METHOD
  ;; chain handles replacement arguments and NEXT-METHOD-P.
  (let ((fields (%method-fields (%mop-method method))))
    (or (svref fields 4)
        (let ((callable (%method-callable method)))
          (setf (svref fields 4)
                (lambda (arguments next-methods)
                  (%effective-call callable (mapcar #'%method-callable next-methods) arguments)))))))

(defun %method-generic-function (method)
  (%mop-method method)
  (let ((table (%read-cell '*generic-states* nil)) (found nil))
    (when table
      (maphash (lambda (fn state)
                 (when (and (not found) (find method (car state) :key #'fifth))
                   (setf found fn)))
               table))
    found))

;;; The methods, and their generic functions, with SPECIALIZER among
;;; their specializers.
(defun %specializer-spec-p (specializer spec)
  (if (consp spec)
      (and (%class-instance-p specializer 'egcl-mop:eql-specializer)
           (eql (second spec) (%eql-specializer-object specializer)))
      (and (%meta-p specializer) (eq spec (%meta-name specializer)))))

(defun %specializer-direct-pairs (specializer)
  (let ((table (%read-cell '*generic-states* nil)) (out nil))
    (when table
      (maphash (lambda (fn state)
                 (dolist (row (car state))
                   (when (and (fifth row)
                              (find-if (lambda (spec) (%specializer-spec-p specializer spec))
                                       (third row)))
                     (push (cons fn (fifth row)) out))))
               table))
    out))

(defun %specializer-direct-methods (specializer)
  (mapcar #'cdr (%specializer-direct-pairs specializer)))

(defun %specializer-direct-generic-functions (specializer)
  (let ((out nil))
    (dolist (pair (%specializer-direct-pairs specializer) out)
      (unless (member (car pair) out) (push (car pair) out)))))

;;; COMPUTE-APPLICABLE-METHODS-USING-CLASSES: the methods applicable to
;;; arguments of CLASSES, most specific first. The second value is NIL
;;; when an EQL specializer makes the answer depend on the arguments.
(defun %compute-applicable-methods-using-classes (gf classes)
  (let* ((state (%mop-generic gf))
         (order (cddr state))
         (precedences (mapcar #'%class-precedence-list classes))
         (applicable nil))
    (dolist (row (car state))
      (let ((specs (third row)) (ok t))
        (loop for spec in specs for cpl in precedences
              do (cond ((consp spec) (return-from %compute-applicable-methods-using-classes
                                       (values nil nil)))
                       ((eq spec t))
                       ((not (find spec cpl :key #'%meta-name)) (setf ok nil))))
        (when (and ok (fifth row)) (push row applicable))))
    (flet ((earlier (a b)
             ;; Compare specializers in argument precedence order.
             (dolist (i order nil)
               (let* ((cpl (nth i precedences))
                      (pa (position (nth i (third a)) cpl :key #'%meta-name))
                      (pb (position (nth i (third b)) cpl :key #'%meta-name)))
                 (setf pa (or pa (length cpl)) pb (or pb (length cpl)))
                 (cond ((< pa pb) (return t))
                       ((> pa pb) (return nil)))))))
      (values (mapcar #'fifth (stable-sort applicable #'earlier)) t))))

;;; COMPUTE-APPLICABLE-METHODS (CLHS 7.6.6): the methods applicable to
;;; ARGUMENTS, most specific first. Keyword arguments are not checked.
(defun %standard-compute-applicable-methods (next gf arguments)
  (declare (ignore next))
  (let* ((state (%mop-generic gf)) (order (cddr state)) (sorted nil))
    (dolist (row (car state))
      (when (and (>= (length arguments) (length (third row))) (%applicable row arguments))
        (setf sorted (%insert row sorted arguments order nil))))
    (mapcar #'%row-method sorted)))

;;; The standard DESCRIBE-OBJECT: the object and its type, and the slots
;;; of a standard object or condition.
(defun %standard-describe-object (next object stream)
  (declare (ignore next))
  (format stream "~&~S~%  [~S]~%" object (type-of object))
  (let ((storage (%instance-storage object)))
    (when (%instance-p storage)
      (let ((slots (%meta-slots (%instance-class storage))))
        (when slots
          (format stream "~%Slots:~%")
          (dolist (slot slots)
            (if (%slot-boundp object (car slot))
                (format stream "  ~S = ~S~%" (car slot) (%slot-value object (car slot)))
                (format stream "  ~S: unbound~%" (car slot))))))))
  (values))

;;; The standard PRINT-OBJECT method: the printer's default representation
;;; of OBJECT, which user methods reach with CALL-NEXT-METHOD.
(defvar *%default-print* nil)

(defun %standard-print-object (next object stream)
  (declare (ignore next))
  (let ((*%default-print* object))
    (format stream (if *print-escape* "~S" "~A") object))
  object)

;;; The standard methods of UPDATE-INSTANCE-FOR-REDEFINED-CLASS and
;;; MAKE-INSTANCES-OBSOLETE (CLHS 4.3.6).
(defun %standard-update-instance-method (next instance added discarded plist &rest initargs)
  (declare (ignore next discarded plist))
  (%standard-update-for-redefined-class instance added initargs))

;;; The standard UPDATE-INSTANCE-FOR-DIFFERENT-CLASS (CLHS 7.2.2): the
;;; local slots CURRENT's class added take their initargs or initforms.
(defun %standard-update-for-different-class (next previous current &rest initargs)
  (declare (ignore next))
  (let ((old (%meta-slots (%instance-class (%instance-storage previous)))) (added nil))
    (dolist (slot (%meta-slots (%instance-class (%instance-storage current))))
      (unless (or (fourth slot) (assoc (car slot) old)) (push (car slot) added)))
    (%run-shared-initialize current (nreverse added) initargs)))

;;; The standard SLOT-MISSING (CLHS): an error.
(defun %standard-slot-missing (next class object name operation &optional new-value)
  (declare (ignore next class new-value))
  (error "The slot ~S is missing from the object ~S (~S)" name object operation))

;;; The standard NO-NEXT-METHOD (CLHS): an error.
(defun %standard-no-next-method (next generic method &rest args)
  (declare (ignore next method))
  (error "There is no next method for ~S with arguments ~S"
         (or (and (functionp generic) (%generic-state generic) (%generic-function-name generic))
             generic)
         args))

;;; FUNCTION-KEYWORDS (CLHS): METHOD's keyword parameters, and whether it
;;; has &ALLOW-OTHER-KEYS.
(defun %standard-function-keywords (next method)
  (declare (ignore next))
  (let ((signature (svref (%method-fields (%mop-method method)) 3)))
    (values (copy-list (third signature)) (eq (second signature) :allow))))

;;; The standard MAKE-LOAD-FORM methods (CLHS): a named class is found by
;;; name; other objects need a method of their own.
(defun %standard-make-load-form (next object &optional environment)
  (declare (ignore next environment))
  (if (and (%meta-p object) (%meta-name object) (eq (find-class (%meta-name object) nil) object))
      (list 'find-class (list 'quote (%meta-name object)))
      (error "~S has no MAKE-LOAD-FORM method to put it in a compiled file" object)))

(defun %standard-make-instances-obsolete (next class)
  (declare (ignore next))
  (%make-class-obsolete (if (%meta-p class) class (find-class class)))
  class)

;;; COMPUTE-CLASS-PRECEDENCE-LIST (CLHS 4.3.5, AMOP 5.5): computed afresh
;;; from the direct superclasses.
(defun %standard-compute-class-precedence-list (class)
  (%compute-precedence (%mop-class class)))

;;; ENSURE-CLASS (AMOP 5.5): define or redefine the class NAME from
;;; canonicalized slot specifications (plists with :NAME, :INITARGS,
;;; :INITFORM, :INITFUNCTION, :READERS, :WRITERS, :ALLOCATION, :TYPE,
;;; :DOCUMENTATION) and default initargs (INITARG FORM FUNCTION).
(defun %ensure-class (name &rest initargs &key direct-superclasses direct-slots
                                            direct-default-initargs (metaclass 'standard-class)
                      &allow-other-keys)
  (declare (ignore initargs))
  (let* ((metaclass (if (%meta-p metaclass) (%meta-name metaclass) metaclass))
         (bases (or (mapcar (lambda (c) (if (%meta-p c) (%meta-name c) c)) direct-superclasses)
                    (list (if (%funcallable-metaclass-p (find-class metaclass))
                              'egcl-ext:funcallable-standard-object
                              'standard-object))))
         (probe (%new-meta name)))
    (setf (%meta-parents probe) (mapcar (lambda (base) (find-class base)) bases))
    (%define-class name bases (mapcar #'%meta-name (%compute-precedence probe))
                   (mapcar (lambda (spec)
                             (list (getf spec :name) (getf spec :initargs)
                                   (getf spec :initfunction)
                                   (eq (getf spec :allocation) :class)
                                   (list :initform (getf spec :initform) :type (getf spec :type t)
                                         :allocation (getf spec :allocation :instance)
                                         :readers (getf spec :readers) :writers (getf spec :writers)
                                         :documentation (getf spec :documentation))))
                           direct-slots)
                   (mapcar (lambda (row) (cons (first row) (third row))) direct-default-initargs)
                   metaclass)))

;;; Slot access for instances of a user metaclass (AMOP 5.5). The
;;; library's SLOT-VALUE and kin call the SLOT-...-USING-CLASS generics
;;; with the effective slot definition; their standard methods reach the
;;; slot directly through these.
(defun %mop-effective-slot (class name)
  (find name (%class-slots class) :key #'%slot-definition-name))

(defun %standard-slot-value (object slotd)
  (%raw-slot-value object (%slot-definition-name slotd)))
(defun %standard-write-slot (value object slotd)
  (%raw-write-slot object (%slot-definition-name slotd) value))
(defun %standard-slot-boundp (object slotd)
  (%raw-slot-boundp object (%slot-definition-name slotd)))
(defun %standard-slot-makunbound (object slotd)
  (%raw-slot-makunbound object (%slot-definition-name slotd)))

;;; COMPUTE-DEFAULT-INITARGS's standard method, and MAKE-INSTANCE's use of
;;; it for a class with a user metaclass: (INITARG FORM FUNCTION) rows.
(defun %standard-compute-default-initargs (class)
  (%standard-class-default-initargs class))

(defun %protocol-default-initargs (class args)
  (let ((missing nil))
    (dolist (row (funcall 'egcl-mop:compute-default-initargs class))
      (unless (or (assoc (first row) missing)
                  (loop for tail on args by #'cddr thereis (eq (car tail) (first row))))
        (push row missing)))
    (append args (loop for row in (nreverse missing) append (list (first row) (funcall (third row)))))))

;;; The class of the generic function NAME, from DEFGENERIC's
;;; :GENERIC-FUNCTION-CLASS or ENSURE-GENERIC-FUNCTION (#780): a user
;;; subclass of STANDARD-GENERIC-FUNCTION. Dispatch, CLASS-OF and TYPEP
;;; then see the generic as an instance of it.
(defun %set-generic-function-class (name class)
  (let ((fn (fdefinition name))
        (class (if (%meta-p class) class (find-class class))))
    (unless (%generic-state fn)
      (error "~S does not name a generic function" name))
    (unless (%inherits-name class 'generic-function)
      (error "~S is not a subclass of GENERIC-FUNCTION" (%meta-name class)))
    (let ((table (or (%read-cell '*generic-classes* nil)
                     (setf *generic-classes* (make-hash-table :test 'eq)))))
      (if (eq (%meta-name class) 'standard-generic-function)
          (remhash fn table)
          (setf (gethash fn table) class)))
    fn))

(defun %ensure-generic-function (name &key (lambda-list nil supplied)
                                   (argument-precedence-order nil order-p)
                                   generic-function-class method-class &allow-other-keys)
  (let* ((existing (and (fboundp name) (fdefinition name)))
         (state (and existing (%generic-state existing))))
    (when (and existing (not state)) (error 'program-error))
    (when (or (not existing) supplied order-p method-class)
      (funcall (find-symbol "ENSURE-LIVE-GENERIC" "EGCL.XC") name
               (if (or supplied (not existing)) lambda-list (%generic-function-lambda-list existing))
               supplied argument-precedence-order order-p state
               (if (%meta-p method-class) (%meta-name method-class) method-class))))
  (when generic-function-class
    (%set-generic-function-class name generic-function-class))
  (fdefinition name))

;;; MAKE-LOAD-FORM objects in compiled files (CLHS 3.2.4.4, #769). For each
;;; object, COMPILE-FILE emits a DEFINE-LOAD-FORM-OBJECT with its creation
;;; and initialization forms as functions, then references it through
;;; LOAD-FORM-OBJECT. The first reference creates the object, records it,
;;; and then initializes it; references the initialization makes to other
;;; objects create and initialize those first.
(defvar *%load-form-objects* nil)

(defun %load-form-table ()
  (or (%read-cell '*%load-form-objects* nil)
      (setf *%load-form-objects* (make-hash-table :test 'equal))))

(defun %define-load-form-object (id create initialize &optional needs before)
  (unless (gethash id (%load-form-table))
    (setf (gethash id (%load-form-table)) (vector create initialize nil nil needs before)))
  id)

(defun %load-form-object (id)
  ;; A creation form cannot run until its inputs exist. An initializer
  ;; that depends on a creation in progress can wait until it completes.
  (let ((pending nil) (table (%load-form-table)))
    (labels ((initialize (entry)
               (dolist (need (svref entry 4))
                 (unless (create need) (return-from initialize nil)))
               (when (svref entry 1) (funcall (svref entry 1)))
               t)
             (create (key)
               (let ((entry (or (gethash key table) (error "No load form for object ~S" key))))
                 (case (svref entry 2)
                   (:creating nil)
                   ((t) entry)
                   (otherwise
                    (setf (svref entry 2) :creating)
                    (unwind-protect
                         (progn
                           (dolist (need (svref entry 5))
                             (unless (create need) (return-from create nil)))
                           (setf (svref entry 3) (funcall (svref entry 0))
                                 (svref entry 2) t))
                      (when (eq (svref entry 2) :creating) (setf (svref entry 2) nil)))
                    (if (initialize entry)
                        ;; Complete newly unblocked initializers before
                        ;; returning to the form that depends on them.
                        (let ((waiting pending))
                          (setf pending nil)
                          (dolist (other waiting)
                            (unless (initialize other) (push other pending))))
                        (push entry pending))
                    entry)))))
      (let ((entry (create id)))
        (unless entry (error "Circular MAKE-LOAD-FORM creation dependency"))
        (loop while pending do
          (unless (initialize (pop pending)) (error "Circular MAKE-LOAD-FORM creation dependency")))
        (svref entry 3)))))
