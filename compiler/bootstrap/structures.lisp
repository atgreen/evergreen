;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Ordinary DEFSTRUCT definitions in the target world. Plans are Lisp
;;; data so the first layouts can describe the compiler's own structures.
(in-package #:egcl.xc)

(defun structure-slot (spec inherited)
  (destructuring-bind (name &optional (init (getf inherited :init)) &rest options)
      (if (symbolp spec) (list spec) spec)
    (check-type name symbol)
    (destructuring-bind (&key (type (getf inherited :type t))
                          (read-only (getf inherited :read-only)))
        options
      (when (and (not read-only) (getf inherited :read-only))
        (error "Cannot make inherited slot ~S writable" name))
      (list :name name :init init :type type :read-only (not (null read-only))))))

(defun structure-slots (parent overrides local)
  ;; Each parent's slots remain a prefix, even with child overrides.
  (let ((slots (copy-list (getf parent :slots))) (seen nil))
    (dolist (spec overrides)
      (let* ((name (if (consp spec) (first spec) spec))
             (cell (member name slots :key (lambda (slot) (getf slot :name)))))
        (unless (and cell (not (member name seen)))
          (error "Unknown or repeated inherited slot ~S" name))
        (push name seen)
        (setf (first cell) (structure-slot spec (first cell)))))
    (setf slots (append slots (mapcar (lambda (spec) (structure-slot spec nil)) local)))
    (let ((names (mapcar (lambda (slot) (getf slot :name)) slots)))
      (unless (= (length names) (length (remove-duplicates names)))
        (error "Duplicate structure slot in ~S" names)))
    slots))

(defun keyword-constructor (name slots)
  ;; A slot named T, NIL, or a special variable cannot be used directly
  ;; as the constructor's variable. Give every keyword a private binding.
  (let ((parameters nil) (values nil))
    (dolist (slot slots)
      (let* ((text (symbol-name (getf slot :name)))
             (var (make-symbol text)))
        (push (list (list (intern text :keyword) var) (getf slot :init)) parameters)
        (push var values)))
    (list :name name :lambda-list (cons '&key (nreverse parameters))
          :values (nreverse values))))

(defun positional-constructor (name parameters slots)
  ;; The lambda list controls binding order. The layout controls the
  ;; distinct order in which the resulting values enter the object.
  (let ((section nil) (bound nil) (args nil))
    (dolist (item parameters)
      (cond ((member item '(&optional &rest &key &allow-other-keys &aux))
             (setf section item)
             (push item args))
            (t
             (let* ((head (if (consp item) (first item) item))
                    (var (if (and (eq section '&key) (consp head)) (second head) head))
                    (slot (find var slots :key (lambda (slot) (getf slot :name)))))
               (unless (and var (symbolp var) (not (member var bound))
                            (not (member var lambda-list-keywords))
                            (not (keywordp var)) (not (eq var t)))
                 (error "Invalid constructor variable ~S" var))
               (push var bound)
               (push (if (and slot (member section '(&optional &key))
                              (or (atom item) (null (cdr item))))
                         (list head (getf slot :init))
                         item)
                     args)))))
    (list :name name :lambda-list (nreverse args)
          :values (loop for slot in slots for var = (getf slot :name)
                        collect (if (member var bound) var (getf slot :init))))))

(defun nested-structure-form (s form)
  ;; EVAL installs the structure globally. Capture each slot initializer
  ;; here, but invoke it in the constructor only when the slot is omitted.
  (let ((list (standard-name s "LIST"))
        (list* (standard-name s "LIST*"))
        (call (standard-name s "FUNCALL")))
    `(,(standard-name s "EVAL")
      (,list ',(first form) ',(second form)
             ,@(loop for slot in (cddr form)
                     collect (if (and (consp slot) (cdr slot)
                                      (not (known-constant-p s (second slot))))
                                 `(,list* ',(first slot)
                                          (,list ',call (function (lambda () ,(second slot))))
                                          ',(cddr slot))
                                 `',slot))))))

(defun structure-printer-option (head)
  ;; DEFSTRUCT's (NAME option...) head: its (:PRINT-FUNCTION [printer]) or
  ;; (:PRINT-OBJECT [printer]) option, if any. A bare keyword is not one.
  (and (consp head)
       (find-if (lambda (option)
                  (and (consp option) (member (car option) '(:print-function :print-object))))
                (cdr head))))

(defun typed-structure-layout (world name storage parent named offset count)
  ;; A :SLOT consumes one constructor argument. The remaining entries
  ;; initialize padding and name tags, including those of ancestors.
  (let* ((inherited (getf parent :elements))
         (element (if (consp storage) (second storage) t))
         (padding (cond ((eq element t) nil)
                        ((eq element (target-symbol world "CL" "CHARACTER")) (code-char 0))
                        ((eq element (target-symbol world "CL" "DOUBLE-FLOAT")) 0d0)
                        (t 0))))
    (when (and named (not (typep name element)))
      (error "Structure name ~S is not of element type ~S" name element))
    (list :storage storage
          :name-index (and named (+ (length inherited) (or offset 0)))
          :elements (append inherited (make-list (or offset 0) :initial-element padding)
                            (when named (list (list 'quote name)))
                            (make-list count :initial-element :slot)))))

(defun structure-plan (world form layouts &optional typed)
  "Return an ordinary layout and constructor bindings. LAYOUTS maps
target names to preceding plans. No defaults run at definition time."
  (destructuring-bind (op head &rest body) form
    (unless (eq op (target-symbol world "CL" "DEFSTRUCT"))
      (error "Expected DEFSTRUCT"))
    (destructuring-bind (name &rest options) (if (symbolp head) (list head) head)
      (unless (and name (symbolp name)
                   (not (equal (symbol-home world name) "COMMON-LISP")))
        (error "Invalid structure name ~S" name))
      (let ((constructors nil) (settings nil) (doc (when (stringp (car body)) (pop body))))
        (dolist (option options)
          (destructuring-bind (key &rest args) (if (symbolp option) (list option) option)
            (cond ((eq key :constructor) (push args constructors))
                  ((assoc key settings) (error "Duplicate structure option ~S" key))
                  ((eq key :type)
                   (unless (and (= 1 (length args))
                                (or (eq (car args) (target-symbol world "CL" "VECTOR"))
                                    (eq (car args) (target-symbol world "CL" "LIST"))
                                    (and (consp (car args)) (eq (caar args) (target-symbol world "CL" "VECTOR"))
                                         (= 2 (length (car args))))))
                     (error "Unsupported structure representation ~S" args))
                   (push (cons key args) settings))
                  ((eq key :named)
                   (when args (error "Invalid :NAMED option ~S" args))
                   (push (list key t) settings))
                  ((eq key :initial-offset)
                   (unless (and (= (length args) 1) (typep (car args) '(integer 0 *)))
                     (error "Invalid :INITIAL-OFFSET option ~S" args))
                   (push (cons key args) settings))
                  ((eq key :include)
                   (unless args (error "Missing included structure"))
                   (push (cons key args) settings))
                  ((member key '(:conc-name :predicate :copier))
                   (unless (and (null (cdr args))
                                (or (symbolp (car args))
                                    (and (eq key :conc-name)
                                         (or (stringp (car args)) (characterp (car args))))))
                     (error "Invalid ~S option ~S" key args))
                   (push (cons key args) settings))
                  (t (error "Unsupported structure option ~S" key)))))
        (flet ((generated (&rest parts)
                 (target-symbol world nil (apply #'concatenate 'string parts)))
               (setting (key default)
                 (let ((entry (assoc key settings)))
                   (if (and entry (or (cdr entry) (eq key :conc-name)))
                       (second entry)
                       (funcall default)))))
          (let* ((text (symbol-name name))
                 (type (second (assoc :type settings)))
                 (storage (if (and (consp type) (eq (second type) t)) (first type) type))
                 (include (cdr (assoc :include settings)))
                 (parent (and include
                              (or (if storage
                                      (and typed (gethash (car include) typed))
                                      (gethash (car include) layouts))
                                  (error "Unknown included structure ~S" (car include)))))
                 (named (assoc :named settings))
                 (offset (second (assoc :initial-offset settings)))
                 (slots (structure-slots parent (cdr include) body))
                 (prefix (setting :conc-name (lambda () (concatenate 'string text "-"))))
                 (ctors nil))
            (when (and (or offset named) (not storage))
              (error ":INITIAL-OFFSET and :NAMED require :TYPE"))
            (when (and storage (not named) (second (assoc :predicate settings)))
              (error "Unnamed typed structures cannot define predicates"))
            (when (and parent storage (not (equal storage (getf parent :storage))))
              (error "Incompatible included structure representation ~S" (car include)))
            (when (and (cdr constructors) (member '(nil) constructors :test #'equal))
              (error "Cannot suppress and define constructors together"))
            (dolist (spec (if constructors (nreverse constructors) (list nil)))
              (destructuring-bind (&optional (ctor (generated "MAKE-" text)) (args nil boa-p)) spec
                (check-type ctor symbol)
                (when (and (null ctor) boa-p)
                  (error "Invalid suppressed constructor"))
                (when ctor
                  (when (find ctor ctors :key (lambda (plan) (getf plan :name)))
                    (error "Repeated constructor ~S" ctor))
                  (push (if boa-p (positional-constructor ctor args slots)
                            (keyword-constructor ctor slots))
                        ctors))))
            (let* ((layout (when storage
                             (typed-structure-layout world name storage parent named offset (length body))))
                   (indices (when storage
                              (loop for item in (getf layout :elements) for i from 0
                                    when (eq item :slot) collect i))))
              (append layout
                      (list :name name :documentation doc :parent (car include)
                            :predicate (setting :predicate (lambda () (generated text "-P")))
                            :copier (setting :copier (lambda () (generated "COPY-" text)))
                            :constructors (nreverse ctors)
                            :slots (loop for slot in slots for key = (getf slot :name)
                                         for index from 0
                                         for accessor = (if prefix
                                                            (generated (string prefix) (symbol-name key))
                                                            key)
                                         collect (let ((entry (copy-list slot)))
                                                   (setf (getf entry :index) (if storage (pop indices) index)
                                                         (getf entry :accessor) accessor)
                                                   entry)))))))))))

(defun structure-plans (s plan)
  ;; A typed structure may share a name with a DEFTYPE. Never give
  ;; a list or vector structure a native layout or a class identity.
  (if (getf plan :storage) (session-typed-structures s) (session-layouts s)))

(defun structure-signature (plan)
  (cons (if (getf plan :storage)
            (list (getf plan :parent) (getf plan :storage) (getf plan :elements))
            (getf plan :parent))
        (loop for slot in (getf plan :slots)
              collect (list (getf slot :name) (getf slot :type)
                            (getf slot :read-only)))))

(defun register-structure-plan (s plan resident)
  (when (getf plan :storage)
    (return-from register-structure-plan
      (setf (gethash (getf plan :name) (session-typed-structures s)) plan)))
  ;; Layout positions are permanent for the life of the image. Reloading
  ;; may replace defaults, but existing instances retain their slot order.
  (let* ((name (getf plan :name)) (layouts (session-layouts s))
         (old (gethash name layouts)))
    (when (and (getf plan :parent) (not (gethash (getf plan :parent) layouts)))
      (error "Missing included structure ~S" (getf plan :parent)))
    (if old
        (progn
          (unless resident (error "Duplicate structure ~S" name))
          (unless (equal (structure-signature old) (structure-signature plan))
            (error "Incompatible structure layout ~S" name)))
        (vector-push-extend name (session-layout-order s)))
    (setf (gethash name layouts) plan)))

(defun vector-structure-definitions (world plan)
  ;; The tag, if present, is part of the sequence, not a slot.
  (let* ((storage (getf plan :storage))
         (list-p (eq storage (target-symbol world "CL" "LIST")))
         (element (if (consp storage) (second storage) t))
         (slots (getf plan :slots))
         (elements (getf plan :elements))
         (tag (getf plan :name-index))
         (predicate (getf plan :predicate))
         (object (make-symbol "OBJECT")) (value (make-symbol "VALUE"))
         (aref (target-symbol world "CL" (if list-p "NTH" "AREF")))
         (setf (target-symbol world "CL" "SETF"))
         (defun (target-symbol world "CL" "DEFUN"))
         (copier (getf plan :copier)))
    (append
     (loop for ctor in (getf plan :constructors)
           for values = (getf ctor :values)
           for contents = (loop for entry in elements
                                collect (if (eq entry :slot) (pop values) entry))
           collect `(,defun ,(getf ctor :name) ,(getf ctor :lambda-list)
                      ,(if list-p
                           `(list ,@contents)
                           `(,(target-symbol world "CL" "MAKE-ARRAY") ,(length elements)
                             :element-type ',element :initial-contents (list ,@contents)))))
     (when (and tag predicate)
       (list `(,defun ,predicate (,object)
                ,(if list-p
                     `(and (listp ,object) (eq (,aref ,tag ,object) ',(getf plan :name)))
                     `(and (vectorp ,object) (< ,tag (array-total-size ,object))
                           (eq (,aref ,object ,tag) ',(getf plan :name)))))))
     (when copier
       (list `(,defun ,copier (,object)
                (,(target-symbol world "CL" (if list-p "COPY-LIST" "COPY-SEQ")) ,object))))
     (loop for slot in slots for accessor = (getf slot :accessor)
           for index = (getf slot :index)
           for ref = (if list-p (list aref index object) (list aref object index))
           collect `(,defun ,accessor (,object) ,ref)
           unless (getf slot :read-only)
             collect `(,defun (,setf ,accessor) (,value ,object) (,setf ,ref ,value))))))

(defun structure-definitions (world plan)
  "Expand a plan into target DEFUNs. Internal operators carry symbolic
layout names until the unit is linked. Only constructor operands are
ordinary source expressions."
  (let ((defun (target-symbol world "CL" "DEFUN"))
        (setf (target-symbol world "CL" "SETF"))
        (name (getf plan :name))
        (definitions nil))
    (flet ((define (function args operation)
             (when function
               (when (find function definitions :key #'second :test #'equal)
                 (error "Duplicate generated structure function ~S" function))
               (push (list defun function args operation) definitions))))
      (dolist (ctor (getf plan :constructors))
        (define (getf ctor :name) (getf ctor :lambda-list)
                (list* '%allocate-structure name (getf ctor :values))))
      (let ((object (make-symbol "OBJECT")))
        (define (getf plan :predicate) (list object) (list '%structure-p name object))
        ;; Copy the actual layout, including the extension slots of a child.
        (define (getf plan :copier) (list object) (list '%copy-structure name object)))
      (dolist (slot (getf plan :slots))
        (let ((accessor (getf slot :accessor))
              (index (getf slot :index))
              (object (make-symbol "OBJECT"))
              (value (make-symbol "VALUE")))
          (define accessor (list object) (list '%structure-ref name index object))
          (unless (getf slot :read-only)
            (define (list setf accessor) (list value object)
                    (list '%structure-set name index object value))))))
    (nreverse definitions)))

(defun structure-lineage (layouts name)
  "Return the effective layout first, followed by each included layout."
  (let ((path nil))
    (loop while name do
      (when (member name path) (error "Circular structure inclusion at ~S" name))
      (push name path)
      (let ((plan (or (gethash name layouts) (error "Unknown structure ~S" name))))
        (setf name (getf plan :parent))))
    (nreverse path)))

(defun structure-descendants (layouts order)
  "Include each layout itself. Preserve definition order without
searching unrelated layouts for every accessor in the unit."
  (let ((index (make-hash-table)))
    (dolist (name (reverse order) index)
      (dolist (ancestor (structure-lineage layouts name))
        (push name (gethash ancestor index))))))
