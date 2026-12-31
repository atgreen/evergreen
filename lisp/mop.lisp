;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(declaim (special *generic-classes* *class-table* *generic-states* *generic-names* *generic-lambda-lists* *metaclass-precedences* *receiver-profiles* *structure-classes* *derived-types* *derived-type-index* *effective-methods* *class-generation* *%default-print* egcl-mop::*type-expanders*))
(declaim (special *structure-row-cache* *structure-row-generation*))

;;; DEFTYPE in a running image registers an expander for run-time TYPEP
;;; and SUBTYPEP. Rows are (NAME . EXPANDER), the expander taking the
;;; whole specifier.
(defun %register-type (name expander)
  (let ((rows (%read-cell '*derived-types* nil)) (kept nil))
    (loop while rows do
      (unless (eq (car (car rows)) name) (setf kept (cons (car rows) kept)))
      (setf rows (cdr rows)))
    (setf *derived-types* (cons (cons name expander) kept)))
  ;; Indexed by name, so expanding a type costs the same however many
  ;; DEFTYPEs the image has.
  (setf (gethash name (or (%read-cell '*derived-type-index* nil)
                          (setf *derived-type-index* (make-hash-table :test 'eq))))
        expander)
  (%register-type-expander name expander)
  name)

;;; EGCL-MOP::*TYPE-EXPANDERS*, also CL::*TYPE-EXPANDERS*, has the old
;;; Evergreen's shape for ports that
;;; expand DEFTYPEs themselves: rows (NAME EXPANDER), newest first, the
;;; expander taking the specifier's arguments without its name.
(defun %register-type-expander (name expander)
  (let ((rows (%read-cell 'egcl-mop::*type-expanders* nil)) (kept nil))
    (loop while rows do
      (unless (eq (car (car rows)) name) (setf kept (cons (car rows) kept)))
      (setf rows (cdr rows)))
    (setf egcl-mop::*type-expanders*
          (cons (list name (lambda (&rest arguments) (funcall expander (cons name arguments))))
                (nreverse kept)))))

(defun %expand-type (spec)
  (let ((index (%read-cell '*derived-type-index* nil)))
    (when index
      (dotimes (i 128)
        (let ((expander (gethash (if (consp spec) (car spec) spec) index)))
          (unless expander (return))
          (setf spec (funcall expander spec)))))
    spec))

;;; Structures defined in a resident session register their name, their
;;; :INCLUDE chain (most specific first) and a compiled type test. Method
;;; dispatch and run-time TYPEP use these rows.
(defun %register-structure (name lineage test slots &optional constructor allocator)
  ;; Rows are (NAME LINEAGE TEST DEPTH SLOTS CONSTRUCTOR ALLOCATOR). Car and cdr walks keep the MOP
  ;; library from linking sequence functions into every unit.
  (let ((rows (%read-cell '*structure-classes* nil)) (kept nil) (depth 0) (tail lineage))
    (loop while tail do (setf depth (+ depth 1) tail (cdr tail)))
    (loop while rows do
      (unless (eq (car (car rows)) name) (setf kept (cons (car rows) kept)))
      (setf rows (cdr rows)))
    (setf *structure-classes*
          (cons (list name lineage test depth slots constructor allocator)
                kept))
    (setf *structure-row-generation*
          (+ (%read-cell '*structure-row-generation* 0) 1))
    (setf *structure-row-cache* nil))
  name)

;;; A structure's type and slot values, (NAME VALUE ...), for EQUALP; NIL
;;; for anything else.
(defun %structure-parts (object &optional limit)
  (let ((row (%structure-row object)))
    (when row
      (cons (car row)
            (loop for slot in (fifth row)
                  while (or (null limit) (plusp limit))
                  collect (funcall (second slot) object)
                  do (when limit (decf limit)))))))

;;; (SETF CLASS-NAME): the class's own name. FIND-CLASS is unchanged
;;; (CLHS CLASS-NAME, AMOP REINITIALIZE-INSTANCE :NAME).
(defun %set-class-name (class name)
  (unless (%meta-p class) (error 'type-error :datum class :expected-type 'class))
  (setf (%meta-name class) name))

;;; #S(NAME slot value ...): call NAME's keyword constructor with each
;;; slot name as a keyword (CLHS 2.4.8.13).
(defun %read-structure (name plist)
  (when (eq name 'random-state)
    (unless (and (consp plist) (eq (car plist) :words)
                 (consp (cdr plist)) (null (cddr plist)))
      (error "Expected #S(RANDOM-STATE :WORDS vector)"))
    (return-from %read-structure (%restore-random-state (second plist))))
  (let ((row (assoc name (%read-cell '*structure-classes* nil))))
    (unless (and row (sixth row))
      (error "#S: ~S is not a structure with a keyword constructor" name))
    (let ((args nil))
      (loop while plist do
        (unless (and (consp plist) (consp (cdr plist))
                     (or (symbolp (car plist)) (stringp (car plist)) (characterp (car plist))))
          (error "#S: malformed slot list for ~S" name))
        (setf args (list* (second plist) (intern (string (car plist)) "KEYWORD") args)
              plist (cddr plist)))
      (apply (sixth row) (nreverse args)))))

(defun %structure-descendant-rows (row rows)
  ;; All rows whose :INCLUDE chain contains ROW's name. A parent's test
  ;; also accepts them, so a cached row is exact only when none matches.
  (let ((name (car row)) (out nil) (tail rows))
    (loop while tail do
      (let ((other (car tail)))
        (when (and (not (eq other row))
                   (member name (second other)))
          (setf out (cons other out))))
      (setf tail (cdr tail)))
    out))

(defun %cache-structure-row (row rows generation)
  ;; Publish an immutable snapshot: (GENERATION (ROW . DESCENDANTS) ...).
  ;; The generation lets a reader reject an entry built before the last
  ;; structure registration.
  (when row
    (let* ((snapshot (%read-cell '*structure-row-cache* nil))
           (entries (and snapshot
                         (eql (car snapshot) generation)
                         (cdr snapshot)))
           (old entries) (known nil))
      (loop while old do
        (when (eq (car (car old)) row) (setf known t))
        (setf old (cdr old)))
      (unless known
        (let* ((entry (cons row (%structure-descendant-rows row rows)))
               (head (list entry))
               (tail head)
               (count 1))
          (setf old entries)
          (loop while (and old (< count 8)) do
            (let ((cell (list (car old))))
              (setf (cdr tail) cell
                    tail cell
                    old (cdr old)
                    count (+ count 1))))
          (setf *structure-row-cache* (cons generation head)))))))

(defun %structure-row (object)
  ;; A parent's test also accepts its descendants, so keep the deepest
  ;; matching chain. A cached row is exact only when none of its
  ;; descendants matches the object. Cache snapshots are immutable and
  ;; carry the generation they were built at, so a concurrent
  ;; registration invalidates them instead of leaving a stale match.
  (let* ((generation (%read-cell '*structure-row-generation* 0))
         (snapshot (%read-cell '*structure-row-cache* nil)))
    (when (and snapshot (eql (car snapshot) generation))
      (let ((cache (cdr snapshot)))
        (loop while cache do
          (let* ((entry (car cache))
                 (row (car entry))
                 (descendants (cdr entry)))
            (when (funcall (car (cdr (cdr row))) object)
              (let ((tail descendants) (deeper nil))
                (loop while tail do
                  (when (funcall (car (cdr (cdr (car tail)))) object)
                    (setf deeper t))
                  (setf tail (cdr tail)))
                (when (and (not deeper)
                           (eql generation
                                (%read-cell '*structure-row-generation* 0)))
                  (return-from %structure-row row)))))
          (setf cache (cdr cache)))))
    (let* ((generation (%read-cell '*structure-row-generation* 0))
           (all (%read-cell '*structure-classes* nil))
           (rows all)
           (best nil) (depth 0))
      (loop while rows do
        (let ((row (car rows)))
          (when (and (> (car (cdr (cdr (cdr row)))) depth)
                     (funcall (car (cdr (cdr row))) object))
            (setf best row depth (car (cdr (cdr (cdr row)))))))
        (setf rows (cdr rows)))
      (when (and best
                 (eql generation
                      (%read-cell '*structure-row-generation* 0))
                 (eq all (%read-cell '*structure-classes* nil)))
        (%cache-structure-row best all generation))
      best)))

;;; Printing standard objects and structures. A PRINT-OBJECT method the
;;; user defined runs first: %RUN-USER-PRINT returns T when one applied.
;;; The standard method, which CALL-NEXT-METHOD reaches, prints the
;;; default representation: while it runs, *%DEFAULT-PRINT* holds the
;;; object, and no user method applies to that object.
(defun %user-print-methods (object stream)
  (let ((state (and (fboundp 'print-object) (%generic-state (fdefinition 'print-object)))))
    (when (and state (not (eq object (%read-cell '*%default-print* nil))))
      (let ((sorted (%applicable-methods (car state) (list object stream) (cdr state))))
        (unless (and (null (cdr sorted)) (%standard-print-row-p (car sorted)))
          sorted)))))

(defun %standard-print-row-p (row)
  (and (eq (first row) :primary)
       (or (eq (second row) '%standard-print-object) (eq (second row) #'%standard-print-object))))

;;; A user PRINT-OBJECT method applies to OBJECT (without running it).
(defun %user-print-method-p (object)
  (and (%user-print-methods object *standard-output*) t))

;;; The name and slots of a structure the printer writes as #S(...), or
;;; NIL: not a structure, or a user PRINT-OBJECT method applies.
(defun %structure-print-parts (object)
  (and (not (%instance-p object)) (not (%meta-p object)) (%structure-row object)
       (not (%user-print-method-p object))
       (let ((parts (%object-print-parts object)))
         (and (eq (car parts) :structure) (cons (second parts) (third parts))))))

(defun %run-user-print (object stream)
  (when (%user-print-methods object stream)
    (funcall (fdefinition 'print-object) object stream)
    t))

;;; Units without hash tables print no identity.
(defun %print-identity (object)
  (when (fboundp '%identity-hash) (funcall '%identity-hash object)))

;;; How OBJECT prints by default: (:STRUCTURE NAME ((SLOT . VALUE) ...)),
;;; (:UNREADABLE TYPE NAME ID) for a class, (:UNREADABLE TYPE NIL ID) for
;;; an instance or random state, or (NIL NIL NIL ID). ID is the identity
;;; hash, stable when a young object moves.
(defun %object-print-parts (object)
  (declare (special *print-readably*))
  (let ((row (and (not (%instance-p object)) (not (%meta-p object)) (%structure-row object))))
    (cond (row
           (let ((out nil) (slots (car (cdr (cdr (cdr (cdr row)))))))
             (loop while slots do
               (setf out (cons (cons (car (car slots)) (funcall (car (cdr (car slots))) object)) out)
                     slots (cdr slots)))
             (let ((ordered nil))
               (loop while out do (setf ordered (cons (car out) ordered) out (cdr out)))
               (list :structure (car row) ordered))))
          ((%meta-p object)
           (list :unreadable (if (%meta-metaclass object) (%meta-name (%meta-metaclass object)) 'class)
                 (%meta-name object) (%print-identity object)))
          ((%instance-p object)
           (list :unreadable (%meta-name (%instance-class object)) nil (%print-identity object)))
          ((random-state-p object)
           (if *print-readably*
               (list :structure 'random-state (list (cons :words (%random-state-words object))))
               (list :unreadable 'random-state nil (%print-identity object))))
          (t (list nil nil nil (%print-identity object))))))

(defun %structure-lineage (object)
  (let ((best (second (%structure-row object))))
    (when best
      (let ((out (list 'structure-object)) (names nil))
        (loop while best do (setf names (cons (car best) names) best (cdr best)))
        (loop while names do (setf out (cons (car names) out) names (cdr names)))
        out))))

(defun %class-direct-names (name)
  ;; The direct superclass names of a class defined in the running image,
  ;; so code compiled later can subclass it.
  (let ((class (find-class name nil)) (names nil))
    (when (and class (%meta-p class) (not (%meta-pending class)))
      (let ((parents (%meta-parents class)))
        (loop while parents do
          (setf names (cons (%meta-name (car parents)) names) parents (cdr parents))))
      (let ((ordered nil))
        (loop while names do (setf ordered (cons (car names) ordered) names (cdr names)))
        (or ordered (list t))))))

(defun %structure-class-test (name)
  (let ((rows (%read-cell '*structure-classes* nil)))
    (loop while rows do
      (when (eq (car (car rows)) name)
        (return-from %structure-class-test (car (cdr (cdr (car rows))))))
      (setf rows (cdr rows)))
    nil))

(declaim (special *custom-method-data*))

;; The resident compiler installs one immutable callable per generic.
;; Look up by callable identity so saved functions survive FMAKUNBOUND.
(defun %register-generic (fn state &optional name lambda-list)
  (unless (%read-cell '*generic-states* nil)
    (setf *custom-method-data* (make-hash-table :test 'eq :weakness :key :synchronized t)
          *generic-states* (make-hash-table :test 'eq)))
  ;; The name and lambda list are what the MOP's readers report.
  (when name
    (unless (%read-cell '*generic-names* nil)
      (setf *generic-names* (make-hash-table :test 'eq)))
    (setf (gethash fn *generic-names*) name)
    (when lambda-list (%note-generic-lambda-list name lambda-list)))
  ;; Linked rows have function names and no host method objects.
  ;; Materialize each target method once so FIND-METHOD has stable identity.
  ;; Keep the list identity used by the standard dispatch guards.
  (loop for cell on (car state) for row = (car cell)
        unless (fifth row) do
          (setf (car cell)
                (append row (list (%method-object (first row) (second row)
                                                  (third row) (fourth row) (seventh (second state)))))))
  (setf (gethash fn *generic-states*) state)
  fn)

(defun %note-generic-lambda-list (name lambda-list &optional derived)
  (unless (%read-cell '*generic-lambda-lists* nil)
    (setf *generic-lambda-lists* (make-hash-table :test 'equal)))
  ;; One derived from a method never replaces a known lambda list.
  (unless (and derived (nth-value 1 (gethash name *generic-lambda-lists*)))
    (setf (gethash name *generic-lambda-lists*) lambda-list)))

(defun %generic-state (fn)
  (let ((table (%read-cell '*generic-states* nil)))
    (when table (gethash fn table))))

;;; STANDARD-METHOD has a private field vector. A subclass needs its own
;;; instance layout for slots, so keep its method data separately.
(defun %method-fields (method)
  (if (eq (%meta-name (%instance-class method)) 'standard-method)
      (%instance-fields method)
      (or (gethash method *custom-method-data*) (error "Uninitialized method ~S" method))))

(defun %method-object (qualifier body specs signature &optional class)
  (let ((fields (vector qualifier body specs signature nil)))
    (if (or (not class) (eq class 'standard-method))
        (%new-instance (find-class 'standard-method) fields)
        (let ((meta (find-class class)))
          (unless (%inherits-name meta 'standard-method)
            (error "Not a STANDARD-METHOD subclass: ~S" class))
          (let* ((args (%defaulted-initargs (%classes-table) meta nil))
                 (method (apply #'allocate-instance meta args)))
            (setf (gethash method *custom-method-data*) fields)
            (apply #'%initialize-instance method args)
            method)))))

(defun %standard-method-qualifiers (next method)
  (declare (ignore next))
  (unless (%class-instance-p method 'standard-method)
    (error 'type-error :datum method :expected-type 'standard-method))
  ;; Several qualifiers are stored as a list, a single one as itself.
  (let ((qualifier (svref (%method-fields method) 0)))
    (cond ((eq qualifier :primary) nil)
          ((consp qualifier) qualifier)
          (t (list qualifier)))))

(defun %same-specializers-p (left right)
  ;; The objects of EQL specializers need not be atoms. EQUAL would
  ;; collapse distinct lists or strings with the same contents.
  (every (lambda (a b)
           (or (eq a b)
               (and (consp a) (consp b) (eql (second a) (second b)))))
         left right))

(defun %lookup-specializer (spec)
  (cond ((%meta-p spec) (class-name spec))
        ((symbolp spec) spec)
        ((and (consp spec) (eq (first spec) 'eql) (= (length spec) 2)) spec)
        (t (list 'eql (%eql-specializer-object spec)))))

(defun %standard-find-method (next generic qualifiers specializers &optional (errorp t))
  (declare (ignore next))
  (let ((state (%generic-state generic)))
    (unless state (error 'type-error :datum generic :expected-type 'generic-function))
    (unless (= (length specializers) (length (cddr state)))
      (error "Wrong number of specializers"))
    (let ((specs (mapcar #'%lookup-specializer specializers)))
      (dolist (row (car state))
        (when (and (%same-specializers-p specs (third row))
                   (equal qualifiers (method-qualifiers (fifth row))))
          (return-from %standard-find-method (fifth row)))))
    (when errorp (error "No matching method"))))

;;; REMOVE-METHOD and ADD-METHOD replace the method list rather than
;;; change it, so caches keyed on the old list's identity are retired.
(defun %checked-generic-state (generic)
  (or (%generic-state generic)
      (error 'type-error :datum generic :expected-type 'generic-function)))

(defun %standard-remove-method (next generic method)
  (declare (ignore next))
  (let ((state (%checked-generic-state generic)))
    (setf (car state) (remove-if (lambda (row) (eq (fifth row) method)) (car state)))
    (%note-update-methods state)
    generic))

(defun %standard-add-method (next generic method)
  (declare (ignore next))
  (unless (%class-instance-p method 'standard-method)
    (error 'type-error :datum method :expected-type 'standard-method))
  (let* ((state (%checked-generic-state generic))
         (fields (%method-fields method))
         (qualifier (svref fields 0)) (specs (svref fields 2))
         (signature (svref fields 3)) (target (second state)))
    (when (%method-generic-function method)
      (error "Method ~S already belongs to a generic function" method))
    (unless (and (= (length specs) (length (cddr state)))
                 (= (first target) (first signature))
                 (eq (null (second target)) (null (second signature)))
                 (or (member (second signature) '(:rest :allow))
                     (every (lambda (key) (member key (third signature))) (third target))))
      (error "Method ~S has an incongruent lambda list for ~S" method generic))
    ;; An explicitly attached method no longer belongs to the DEFGENERIC
    ;; form that originally created it.
    (when (sixth signature) (setf signature (subseq signature 0 5)))
    (setf (car state)
          (cons (list qualifier (svref fields 1) specs signature method)
                (remove-if (lambda (row) (and (equal (first row) qualifier)
                                              (%same-specializers-p (third row) specs)))
                           (car state))))
    (%note-update-methods state)
    generic))

;; Indexed by %PRIMITIVE-INDEX. The first name identifies the class
;; used by receiver profiling.
(defun %primitive-precedences ()
  '#((null symbol list sequence) (cons list sequence)
     (string vector array sequence) (symbol) (character)
     (integer rational real number) (ratio rational real number)
     (single-float float real number) (double-float float real number)
     (complex number) (simple-vector vector array sequence) (string-stream stream)))

(defun %profile-class-name (names index)
  ;; CLASS-OF reports VECTOR for a simple vector. Dispatch still
  ;; distinguishes its more specific precedence from other vectors.
  (let ((name (car (svref names index))))
    (if (eq name 'simple-vector) 'vector name)))

(defun %class-registry ()
  (or (%read-cell '*class-table* nil)
      (let ((table (%make-class-table (lambda (x) x))))
        (%install-class table 'standard-class 'egcl-ext:funcallable-standard-class
                        '(standard-class)
                        '(egcl-ext:funcallable-standard-class standard-class class standard-object t) nil)
        ;; AMOP's default superclass of a funcallable class: its
        ;; instances are functions and standard objects.
        (%install-class table 'egcl-ext:funcallable-standard-class 'egcl-ext:funcallable-standard-object
                        '(function standard-object)
                        '(egcl-ext:funcallable-standard-object function standard-object t) nil)
        ;; The AMOP metaobject classes the MOP readers return instances of.
        (dolist (row '((egcl-mop:forward-referenced-class class)
                       (egcl-mop:metaobject standard-object)
                       (egcl-mop:specializer egcl-mop:metaobject)
                       (egcl-mop:eql-specializer egcl-mop:specializer)
                       (egcl-mop:slot-definition egcl-mop:metaobject)
                       (egcl-mop:direct-slot-definition egcl-mop:slot-definition)
                       (egcl-mop:effective-slot-definition egcl-mop:slot-definition)
                       (egcl-mop:standard-slot-definition egcl-mop:slot-definition)
                       (egcl-mop:standard-direct-slot-definition
                        egcl-mop:standard-slot-definition egcl-mop:direct-slot-definition)
                       (egcl-mop:standard-effective-slot-definition
                        egcl-mop:standard-slot-definition egcl-mop:effective-slot-definition)))
          (let ((order (%mop-bootstrap-order table (cdr row))))
            (%install-class table 'standard-class (car row) (cdr row) (cons (car row) order)
                            (%mop-bootstrap-slots (car row)))))
        ;; AMOP: a generic function is a funcallable metaobject, and its
        ;; classes are funcallable standard classes. Both superclasses
        ;; exist only now, after the bootstrap table.
        (let ((funcallable (gethash 'egcl-ext:funcallable-standard-class table)))
          (setf (%meta-parents (gethash 'generic-function table))
                (list (gethash 'egcl-mop:metaobject table)
                      (gethash 'egcl-ext:funcallable-standard-object table)))
          (dolist (name '(generic-function standard-generic-function))
            (setf (%meta-metaclass (gethash name table)) funcallable)))
        (dolist (row (%condition-hierarchy))
          (%install-class table 'standard-class (first row) (or (second row) '(standard-object))
                          (append (third row) '(standard-object t)) nil))
        ;; Publish the name table and its primitive identities together.
        (let* ((names (%primitive-precedences))
               (classes (make-array (length names) :initial-element nil)))
          (dotimes (i (length names))
            (setf (svref classes i) (gethash (%profile-class-name names i) table)))
          (setf *class-table* (cons table classes))))))

(defun %classes-table ()
  (car (%class-registry)))

;;; The slots of the AMOP slot definition classes (AMOP 5.4.2), as
;;; DEFCLASS rows: (NAME INITARGS INITFUNCTION SHARED). Users subclass
;;; these, so their instances hold real slots.
(defun %mop-bootstrap-slots (name)
  (flet ((slot (slot key &optional (default nil defaultp))
           (list slot (list key) (when defaultp (lambda () default)) nil)))
    (case name
      (egcl-mop:standard-slot-definition
       (list (slot 'name :name) (slot 'initargs :initargs nil) (slot 'initform :initform nil)
             (slot 'initfunction :initfunction nil) (slot 'type :type t)
             (slot 'allocation :allocation :instance) (slot 'documentation :documentation nil)))
      (egcl-mop:standard-direct-slot-definition
       (list (slot 'readers :readers nil) (slot 'writers :writers nil)))
      (egcl-mop:standard-effective-slot-definition
       (list (slot 'location :location nil))))))

;;; The precedence below a new bootstrap class: its superclasses' orders
;;; merged left to right, each class once, the last occurrence winning.
(defun %mop-bootstrap-order (table bases)
  (let ((all nil))
    (dolist (base bases)
      (dolist (name (or (%meta-precedence (gethash base table)) (list base 't)))
        (setf all (append (remove name all) (list name)))))
    all))

(defun %environment-class (name environment)
  (funcall (find-symbol "ENVIRONMENT-CLASS" "EGCL.XC") environment name
           (lambda (name bases metaclass)
             (let ((class (%new-meta name)))
               (setf (%meta-metaclass class) (find-class (or metaclass 'standard-class))
                     (%meta-parents class)
                     (loop for base in bases for parent = (find-class base nil environment)
                           when parent collect parent))
               class))))

(defun %find-class (name &optional (errorp t) environment)
  (%require (symbolp name))
  (or (and environment (%environment-class name environment))
      (%lookup-class (%classes-table) name nil)
      ;; A DEFSTRUCT names a class as soon as it is defined (eg2-1odt);
      ;; its STRUCTURE-CLASS is otherwise made when first needed.
      (let ((row (assoc name (%read-cell '*structure-classes* nil))))
        (when row
          (%structure-class (append (second row) (list 'structure-object)))))
      ;; EGCL-THREAD's built-in classes, made when first needed.
      (when (member name '(egcl-thread:mutex egcl-thread:condition-variable egcl-thread:thread))
        (%install-class (%classes-table) 'built-in-class name '(t) (list name t) nil)
        (%lookup-class (%classes-table) name nil))
      (%lookup-class (%classes-table) name errorp)))

;;; (SETF FIND-CLASS). The class keeps its own name; NIL removes the entry.
(defun %set-find-class (name class)
  (%require (symbolp name))
  (when class (%require (%meta-p class)))
  (%note-class-change)
  (let* ((registry (%class-registry)) (table (car registry))
         (names (%primitive-precedences)))
    ;; A replaced or removed name must follow the live table from now
    ;; on, including a later definition under the same name.
    (dotimes (i (length names))
      (when (eq name (%profile-class-name names i))
        (setf (svref (cdr registry) i) nil)))
    (if class (setf (gethash name table) class) (remhash name table)))
  class)

(defun %forward-class (table name)
  (or (gethash name table)
      (let ((class (%new-meta name)))
        (setf (%meta-metaclass class) (%lookup-class table 'egcl-mop:forward-referenced-class t)
              (%meta-pending class) t
              (gethash name table) class))))

(defun %define-class (name bases order slots &optional defaults (metaclass 'standard-class) resolve
                      options resumed)
  (let ((table (%classes-table)))
    ;; Retain the actual class identity and defer slot layout. Wait on
    ;; just one parent at a time, so a diamond finalizes only once.
    (when resolve
      (let* ((parents (mapcar (lambda (base) (%forward-class table base)) bases))
             (missing (find-if #'%meta-pending parents)))
        (when missing
          (let ((class (%forward-class table name)))
            (when (or (not (%meta-pending class))
                      (some (lambda (parent) (%inherits-name parent name)) parents))
              (error "Invalid forward superclass for ~S" name))
            (setf (%meta-parents class) parents
                  (%meta-metaclass class) (%lookup-class table metaclass t)
                  (%meta-waiters missing)
                  (acons name (lambda () (%define-class name bases nil slots defaults metaclass resolve
                                                       options t))
                         (loop for row in (%meta-waiters missing) unless (eq name (car row)) collect row)))
            ;; The class exists now, as an instance of its metaclass.
            (%initialize-class-fields class options (not resumed) slots defaults)
            (return-from %define-class class)))
        (unless order (setf order (funcall resolve name bases #'%class-direct-names)))))
    (let* ((class (%install-class table metaclass name bases order slots defaults))
           (waiting (%meta-waiters class)))
      ;; A class that waited for a parent was initialized when defined.
      (%initialize-class-fields class options (not resumed) slots defaults)
      (setf (%meta-waiters class) nil)
      (dolist (row waiting) (funcall (cdr row)))
      class)))

;;; A class whose metaclass is a user class holds that metaclass's slots.
(defun %user-metaclass-p (metaclass)
  (not (member (%meta-name metaclass) '(standard-class egcl-ext:funcallable-standard-class
                                        structure-class built-in-class))))

;;; Instances of a class whose metaclass is FUNCALLABLE-STANDARD-CLASS or
;;; a subclass of it are functions.
(defun %funcallable-metaclass-p (metaclass)
  (or (eq (%meta-name metaclass) 'egcl-ext:funcallable-standard-class)
      (and (%meta-precedence metaclass)
           (%class-member-p 'egcl-ext:funcallable-standard-class (%meta-precedence metaclass)))))

;;; The initargs the standard methods on a class accept (AMOP 5.4.2).
(defparameter *%class-initargs*
  '(:name :direct-superclasses :direct-slots :direct-default-initargs :documentation))

;;; DEFCLASS made or redefined CLASS. OPTIONS are its options as initargs
;;; (AMOP 5.4.2). With a user metaclass, the class is an instance of it:
;;; a new class is initialized with INITIALIZE-INSTANCE, and a redefined
;;; one with REINITIALIZE-INSTANCE, which keeps the values of slots no
;;; initarg gives (AMOP ENSURE-CLASS-USING-CLASS). INITIALIZE is false
;;; when a class that waited for a forward-referenced parent gets it: it
;;; was initialized when it was defined.
(defun %initialize-class-fields (class options initialize slots defaults)
  (let ((metaclass (%meta-metaclass class)))
    (setf (%meta-options class) options)
    ;; With a user metaclass on either side, the metaclass decides which
    ;; superclasses are valid (AMOP VALIDATE-SUPERCLASS). A
    ;; forward-referenced parent is checked when it is defined.
    (when (and (fboundp 'egcl-mop:validate-superclass)
               (or (%user-metaclass-p metaclass)
                   (some (lambda (p) (and (not (%meta-pending p)) (%user-metaclass-p (%meta-metaclass p))))
                         (%meta-parents class))))
      (dolist (parent (%meta-parents class))
        ;; A funcallable class needs no method for its implicit
        ;; superclass, nor for the STANDARD-OBJECT that older code names.
        (unless (or (%meta-pending parent)
                    (and (member (%meta-name parent)
                                 '(egcl-ext:funcallable-standard-object standard-object))
                         (%funcallable-metaclass-p metaclass))
                    (funcall 'egcl-mop:validate-superclass class parent))
          (error "~S cannot be a superclass of ~S: define a VALIDATE-SUPERCLASS method"
                 (%meta-name parent) (%meta-name class)))))
    (when (%user-metaclass-p metaclass)
      ;; Its instances' slots go through SLOT-VALUE-USING-CLASS and kin.
      (unless (%protocol-class-p (%meta-shared class))
        (push (list '%mop-protocol nil nil nil) (%meta-shared class)))
      (let ((previous (%meta-fields class)))
        (when (or initialize (null previous))
          (unless previous
            (setf (%meta-fields class) (%unbound-fields metaclass)))
          (let ((initargs (append options (%class-initargs class slots defaults))))
            (if previous
                (apply #'reinitialize-instance class initargs)
                (%initialize-class class initargs))))))))

;;; Fields for an instance of CLASS whose local slots are all unbound.
(defun %unbound-fields (class)
  (let ((fields (%new-fields class)) (i 0))
    (dolist (slot (%meta-slots class) fields)
      (unless (fourth slot)
        (setf (svref fields i) (car slot) (svref fields (+ i 1)) '%unbound)
        (setf i (+ i 2))))))

;;; The standard initargs of DEFCLASS's class: its name, superclasses,
;;; canonicalized direct slots and direct default initargs.
(defun %class-initargs (class slots defaults)
  (list :name (%meta-name class)
        :direct-superclasses (%meta-parents class)
        :direct-slots (mapcar (lambda (slot)
                                (let ((info (fifth slot)))
                                  (append (list :name (first slot) :initargs (second slot)
                                                :initfunction (third slot)
                                                :initform (getf info :initform)
                                                :allocation (getf info :allocation :instance)
                                                :type (getf info :type t)
                                                :readers (getf info :readers)
                                                :writers (getf info :writers)
                                                :documentation (getf info :documentation))
                                          (getf info :extra))))
                              slots)
        :direct-default-initargs (mapcar (lambda (row) (list (car row) nil (cdr row))) defaults)))

;;; INITIALIZE-INSTANCE of the new class CLASS, after checking INITARGS
;;; as MAKE-INSTANCE of its metaclass would (CLHS 7.1.2).
(defun %initialize-class (class initargs)
  (let* ((metaclass (%meta-metaclass class))
         (state (%initialization-state))
         (methods (%applicable-methods (car state) (cons class initargs) (cdr state))))
    (%check-initargs (cons (list nil *%class-initargs*) (%meta-slots metaclass)) initargs
                     (append methods (%shared-initialize-methods class)))
    (apply #'initialize-instance class initargs)
    class))

;; The single captured pair owns both the storage and the current function.
;; Neither the instance nor an obsolete target needs a global table entry.
(defun %callable-wrapper (state)
  (lambda (&rest args)
    (let ((fn (cdr state)))
      (unless fn (error 'type-error :datum nil :expected-type 'function))
      (apply fn args))))

(declaim (special *callable-example*))

(defun %callable-state (object)
  (when (functionp object)
    (egcl-prim:closure-capture object (or (%read-cell (quote *callable-example*) nil)
                                         (setf *callable-example* (%callable-wrapper nil))))))

(defun %instance-storage (object)
  (or (car (%callable-state object)) object))

(defun %require-callable (object)
  (or (%callable-state object)
      (error 'type-error :datum object :expected-type 'function)))

(defun %funcallable-instance-function (object)
  (cdr (%require-callable object)))

(defun %set-funcallable-instance-function (object fn)
  (unless (functionp fn) (error 'type-error :datum fn :expected-type 'function))
  (setf (cdr (%require-callable object)) fn))

(defun %standard-initialize (next object &rest args)
  (declare (ignore next))
  (%run-shared-initialize object t args)
  object)

;;; The standard SHARED-INITIALIZE method (CLHS 7.1.4): each slot takes
;;; its leftmost initarg; otherwise a local or shared slot in SLOT-NAMES (T for
;;; all) that is unbound takes its initform.
(defun %standard-shared-initialize (next object slot-names &rest args)
  (declare (ignore next))
  (%shared-initialize-slots object slot-names args))

(defun %shared-initialize-slots (object slot-names args)
  (dolist (slot (%meta-slots (%slots-class (%instance-storage object))))
    (let* ((name (first slot))
           (supplied (and (second slot)
                          (loop for tail on args by #'cddr
                                when (member (car tail) (second slot)) return (cdr tail)))))
      (cond (supplied (%write-slot object name (car supplied)))
            ((and (third slot)
                  (or (eq slot-names t) (member name slot-names))
                  (not (%slot-boundp object name)))
             (%write-slot object name (funcall (third slot)))))))
  object)

;;; CHANGE-CLASS's initargs are the new class's slots' and the keywords
;;; of the applicable UPDATE-INSTANCE-FOR-DIFFERENT-CLASS and
;;; SHARED-INITIALIZE methods (CLHS 7.1.2).
(defun %check-change-initargs (object class args)
  (when args
    (let* ((probe (%new-instance class nil))
           (state (%generic-state (fdefinition 'update-instance-for-different-class)))
           (methods (and state (%applicable-methods (car state) (list object probe) (cdr state)))))
      (%check-initargs (%meta-slots class) args (append methods (%shared-initialize-methods probe))))))

;;; SHARED-INITIALIZE of OBJECT with ARGS, without dispatch while the
;;; standard method is its only one.
(defun %run-shared-initialize (object slot-names args)
  (let ((methods (car (%shared-initialization-state))))
    (if (and (null (cdr methods)) (%standard-shared-initialize-row-p (car methods)))
        (%shared-initialize-slots object slot-names args)
        (apply 'shared-initialize object slot-names args))))

;;; The SHARED-INITIALIZE methods applicable to OBJECT, whose keyword
;;; parameters are valid initargs too (CLHS 7.1.2).
(defun %shared-initialize-methods (object)
  (let ((state (%shared-initialization-state)))
    (%applicable-methods (car state) (list object t) (cdr state))))

(defun %initialize-instance (object &rest args)
  (let ((state (%initialization-state)))
    (%dispatch 'initialize-instance state (cons object args) nil)))

(defun %standard-reinitialize (next object &rest args)
  (declare (ignore next))
  (unless (or (%instance-p (%instance-storage object)) (%meta-p object))
    (error "Expected a standard instance"))
  (%run-shared-initialize object nil args)
  object)

(defun %reinitialize-instance (object &rest args)
  ;; A method can specialize on a structure class, as ironclad's digests
  ;; do; only the standard method needs a standard instance.
  (unless (or (%instance-p (%instance-storage object)) (%meta-p object))
    (let* ((state (%reinitialization-state))
           (sorted (%applicable-methods (car state) (cons object args) (cdr state))))
      (when (or (null sorted) (every #'%standard-reinitialize-row-p sorted))
        (error "Expected a standard instance"))
      (return-from %reinitialize-instance
        (%invoke-chain 'reinitialize-instance (car state) (cdr state) sorted
                       (%select sorted :around) t (cons object args)))))
  (let* ((state (%reinitialization-state))
         (actual (cons object args))
         (sorted (%applicable-methods (car state) actual (cdr state))))
    ;; A class also takes the standard class initargs.
    (%check-initargs (if (%meta-p object)
                         (cons (list nil *%class-initargs*) (%meta-slots (%meta-metaclass object)))
                         (%meta-slots (%instance-class (%instance-storage object))))
                     args (append sorted (%shared-initialize-methods object)))
    (%invoke-chain 'reinitialize-instance (car state) (cdr state) sorted
                   (%select sorted :around) t actual)))

(defun %standard-class-name (next class)
  (declare (ignore next))
  (%meta-name class))

(declaim (special *condition-constructors*))

(defun %install-condition-constructors (table)
  (setf *condition-constructors* table))

(defun %create-instance (meta args)
  (if (%class-member-p 'condition (%meta-precedence meta))
      (let* ((name (%meta-name meta))
             (table (%read-cell '*condition-constructors* nil))
             (ctor (and table (gethash name table))))
        (if ctor (apply ctor args) (apply #'make-condition name args)))
      (%make-standard-instance meta args)))

(defun %make-instance-by-name (next name &rest args)
  (declare (ignore next))
  ;; Redispatch on the class so methods on its metaclass can participate.
  (apply #'make-instance (find-class name) args))

(defun %make-instance-by-class (next class &rest args)
  (declare (ignore next))
  (%create-instance class args))

(defun %make-instance (class &rest args)
  (multiple-value-bind (state standard) (%creation-state)
    (if (and standard (eq (car state) standard) (or (symbolp class) (%meta-p class)))
        ;; Resolve names in the live registry on every call so that
        ;; (SETF FIND-CLASS) takes effect immediately. A miss can still
        ;; materialize a structure or built-in class through FIND-CLASS.
        (%create-instance (if (symbolp class)
                              (or (gethash class (%classes-table)) (find-class class))
                              class)
                          args)
        (%dispatch 'make-instance state (cons class args) nil))))

;;; Advanced by every class definition or redefinition, which can change
;;; any class's slots, defaults or precedence.
(defun %class-generation () (%read-cell '*class-generation* 0))

(defun %note-class-change ()
  (setf *class-generation* (+ (%class-generation) 1)))

;;; What MAKE-INSTANCE of a class needs besides the initargs:
;;; #(GENERATION METHODS SORTED STANDARD-ONLY DEFAULTS KEYS FUNCALLABLE
;;; COMBINATION SHARED-METHODS CHECKED). SORTED are the
;;; INITIALIZE-INSTANCE methods applicable to an instance of the class:
;;; no EQL specializer matches a new object. STANDARD-ONLY when that,
;;; and the applicable SHARED-INITIALIZE methods, are just the standard
;;; methods; DEFAULTS are the default initarg rows in precedence order
;;; and KEYS the slots' initargs. SHARED-METHODS is SHARED-INITIALIZE's
;;; method list and CHECKED the applicable methods of both, whose
;;; keywords are valid initargs. NIL for a class whose metaclass
;;; computes defaults or reaches slots through the MOP protocol.
(defun %instance-plan (meta state)
  (let ((plan (%meta-plan meta)))
    (if (and plan (eql (svref plan 0) (%class-generation)) (eq (svref plan 1) (car state))
             (eq (svref plan 8) (car (%shared-initialization-state))))
        plan
        (setf (%meta-plan meta) (%compute-instance-plan meta state)))))

(defun %compute-instance-plan (meta state)
  (unless (or (null (%meta-precedence meta)) (%meta-pending meta)
              (and (%meta-shared meta) (%protocol-class-p (%meta-shared meta))))
    (let* ((probe (%new-instance meta nil))
           (sorted (%applicable-methods (car state) (list probe) (cdr state)))
           (shared (%shared-initialize-methods probe))
           (defaults nil) (keys nil))
      (dolist (base (%precedence-classes (%classes-table) meta))
        (dolist (row (%meta-defaults base))
          (unless (assoc (car row) defaults) (push row defaults))))
      (dolist (slot (%meta-slots meta))
        (dolist (key (second slot)) (push key keys)))
      (vector (%class-generation) (car state) sorted
              (and sorted (null (cdr sorted)) (%standard-initialize-row-p (car sorted))
                   shared (null (cdr shared)) (%standard-shared-initialize-row-p (car shared)))
              (nreverse defaults) keys (%funcallable-metaclass-p (%meta-metaclass meta))
              (%standard-plan nil sorted) (car (%shared-initialization-state))
              (append sorted shared)))))

(defun %standard-reinitialize-row-p (row)
  (and (eq (first row) :primary)
       (or (eq (second row) '%standard-reinitialize) (eq (second row) #'%standard-reinitialize))))

(defun %standard-initialize-row-p (row)
  (and (eq (first row) :primary)
       (or (eq (second row) '%standard-initialize) (eq (second row) #'%standard-initialize))))

(defun %standard-shared-initialize-row-p (row)
  (and (eq (first row) :primary)
       (or (eq (second row) '%standard-shared-initialize)
           (eq (second row) #'%standard-shared-initialize))))

;;; ARGS followed by the default initargs it does not supply.
(defun %planned-initargs (defaults args)
  (let ((missing nil))
    (dolist (row defaults)
      (unless (loop for tail on args by #'cddr thereis (eq (car tail) (car row)))
        (setf missing (list* (funcall (cdr row)) (car row) missing))))
    (if missing (append args (nreverse missing)) args)))

;;; Each initarg is a slot's or :ALLOW-OTHER-KEYS (CLHS 7.1.2).
(defun %check-planned-initargs (keys args)
  (let ((unknown nil) (allow nil))
    (loop while args do
      (unless (cdr args) (error "Missing initarg value"))
      (cond ((eq (car args) :allow-other-keys) (unless allow (setf allow (cdr args))))
            ((not (and keys (or (eq (car args) (car keys))
                                (member (car args) (cdr keys)))))
             (unless unknown (setf unknown args))))
      (setf args (cddr args)))
    (when (and unknown (not (car allow)))
      (error "Unknown initarg ~S" (car unknown)))))

;;; Allocation and the standard INITIALIZE-INSTANCE in one pass: each
;;; slot takes its leftmost initarg, else its initform.
(defun %planned-fields (meta args)
  (let ((fields (%new-fields meta)) (i 0))
    (dolist (slot (%meta-slots meta))
      (let* ((keys (second slot))
             (supplied (and keys
                            (loop for tail on args by #'cddr
                                  when (or (eq (car tail) (car keys))
                                           (and (cdr keys) (member (car tail) (cdr keys))))
                                    return (cdr tail))))
             (shared (fourth slot)))
        (if shared
            (cond (supplied (setf (svref shared 1) (car supplied)))
                  ((and (third slot) (eq (svref shared 1) '%unbound))
                   (setf (svref shared 1) (funcall (third slot)))))
            (progn
              (setf (svref fields i) (car slot)
                    (svref fields (+ i 1)) (cond (supplied (car supplied))
                                                 ((third slot) (funcall (third slot)))
                                                 (t '%unbound)))
              (setf i (+ i 2))))))
    fields))

(defun %make-standard-instance (meta args)
  (let* ((state (%initialization-state))
         (plan (%instance-plan meta state)))
    (if (null plan)
        (%make-unplanned-instance meta args)
        (let* ((defaults (svref plan 4))
               (args (if defaults (%planned-initargs defaults args) args)))
          (if (svref plan 3)
              (progn
                (%check-planned-initargs (svref plan 5) args)
                (let ((storage (%new-instance meta (%planned-fields meta args))))
                  (if (svref plan 6) (%callable-wrapper (cons storage nil)) storage)))
              (let* ((storage (%new-instance meta (%initialize-fields meta nil nil t)))
                     (object (if (svref plan 6) (%callable-wrapper (cons storage nil)) storage))
                     (sorted (svref plan 2))
                     (combination (svref plan 7)))
                (%check-initargs (%meta-slots meta) args (svref plan 9))
                (%invoke-chain 'initialize-instance (car state) (cdr state) sorted
                               (svref combination 0) t (cons object args) combination)
                object))))))

(defun %make-unplanned-instance (meta args)
  (let* ((args (%defaulted-initargs (%classes-table) meta args))
         (storage (%new-instance meta (%initialize-fields meta nil nil t)))
         (object (if (%funcallable-metaclass-p (%meta-metaclass meta))
                     (%callable-wrapper (cons storage nil))
                     storage))
         (state (%initialization-state))
         (actual (cons object args))
         (sorted (%applicable-methods (car state) actual (cdr state))))
    (%check-initargs (%meta-slots meta) args (append sorted (%shared-initialize-methods object)))
    (%invoke-chain 'initialize-instance (car state) (cdr state) sorted
                   (%select sorted :around) t actual)
    object))

;;; ALLOCATE-INSTANCE: a new instance whose slots are all unbound, with
;;; no initialization. Initargs are accepted and ignored (CLHS 7.1.3).
(defun %standard-allocate-instance (next class &rest initargs)
  (declare (ignore next initargs))
  (let* ((meta (if (%meta-p class) class (find-class class)))
         (allocator (and (eq (%meta-name (%meta-metaclass meta)) 'structure-class)
                         (seventh (assoc (%meta-name meta) (%read-cell '*structure-classes* nil)))))
         (storage (if allocator (return-from %standard-allocate-instance (funcall allocator))
                      (%new-instance meta (%initialize-fields meta nil nil t)))))
    (if (%funcallable-metaclass-p (%meta-metaclass meta))
        (%callable-wrapper (cons storage nil))
        storage)))

(defun %change-class-by-name (next object name &rest args)
  (declare (ignore next))
  (apply #'change-class object (find-class name) args))

(defun %change-class-by-class (next object class &rest args)
  (declare (ignore next))
  (%change-instance-class object class args))

(defun %typep (object type &optional environment)
  (when (and environment (symbolp type))
    (let ((class (%environment-class type environment)))
      (when class (setf type class))))
  ;; A class object and a standard instance: test the instance's class.
  (when (and (%meta-p type) (%instance-p object))
    (return-from %typep (%subclass-p (%instance-class object) type)))
  (setf type (%expand-type type))
  (when (%array-p object)
    (multiple-value-bind (hit known) (%md-typep object type)
      (when known (return-from %typep hit))))
  (cond ((eq type t) t)
        ((%meta-p type) (%subclass-p (class-of object) type))
        ;; EGCL-THREAD's built-in classes have no instances of their own.
        ((member type '(egcl-thread:mutex egcl-thread:condition-variable egcl-thread:thread))
         (eq (type-of object) type))
        ((and (symbolp type) (find-class type nil)
              (or (%instance-p object) (%meta-p object)
                  (member type '(class standard-class built-in-class structure-class
                                 method standard-method method-combination generic-function
                                 standard-generic-function standard-object))
                  (%meta-precedence (find-class type))))
         (%class-instance-p object type))
        ((and (symbolp type) (%structure-class-test type))
         (if (funcall (%structure-class-test type) object) t nil))
        (t (multiple-value-bind (hit known) (%standard-typep object type)
             (if known hit (%basic-typep object type environment))))))

;;; Interpret standard type specifiers at run time. The second value is
;;; NIL for specifiers left to %BASIC-TYPEP, such as condition names.
(defun %standard-typep (object type)
  (if (consp type)
      (%compound-typep object (car type) (cdr type))
      (%atomic-typep object type)))

(defun %rational-p (x) (or (typep x 'integer) (typep x 'ratio)))
(defun %float-p (x) (or (typep x 'single-float) (typep x 'double-float)))
(defun %real-p (x) (or (%rational-p x) (%float-p x)))

(defun %atomic-typep (x type)
  (values
   (case type
     (null (null x)) (atom (atom x)) (cons (consp x)) (list (listp x)) (symbol (symbolp x))
     (restart (%restart-p x))
     (keyword (keywordp x)) (boolean (or (eq x t) (eq x nil)))
     (integer (typep x 'integer)) (fixnum (typep x 'fixnum)) (bignum (typep x 'bignum)) (bit (typep x '(integer 0 1)))
     (ratio (typep x 'ratio)) (rational (%rational-p x)) (real (%real-p x))
     (number (or (%real-p x) (complexp x))) (complex (complexp x)) (float (%float-p x))
     ((single-float short-float) (typep x 'single-float))
     ((double-float long-float) (typep x 'double-float))
     (character (characterp x))
     (base-char (and (characterp x) (< (char-code x) 256)))
     (standard-char (and (characterp x) (standard-char-p x)))
     (extended-char (and (characterp x) (not (< (char-code x) 256))))
     ((function compiled-function) (functionp x))
     (sequence (or (listp x) (vectorp x)))
     ((vector array) (vectorp x)) (simple-array (and (vectorp x) (%simple-storage-p x)))
     (simple-vector (simple-vector-p x))
     (string (stringp x)) (simple-string (simple-string-p x))
     (base-string (and (stringp x) (%element-type-p x 'base-char)))
     (simple-base-string (and (simple-string-p x) (%element-type-p x 'base-char)))
     (bit-vector (bit-vector-p x)) (simple-bit-vector (simple-bit-vector-p x))
     (hash-table (hash-table-p x)) (package (packagep x)) (pathname (pathnamep x))
     (logical-pathname (and (pathnamep x) (stringp (pathname-host x))))
     (stream (streamp x)) (readtable (readtablep x)) (random-state (random-state-p x))
     ((file-stream string-stream synonym-stream two-way-stream echo-stream
       broadcast-stream concatenated-stream)
      (and (streamp x) (eq (%stream-kind x) type)))
     ;; Instances of DEFSTRUCT types without :TYPE.
     (structure-object (if (%structure-lineage x) t nil))
     (otherwise (return-from %atomic-typep (values nil nil))))
   t))

(defun %bound-ok (x bound below)
  (cond ((eq bound '*) t)
        ((consp bound) (if below (< (car bound) x) (< x (car bound))))
        (below (<= bound x))
        (t (<= x bound))))

(defun %in-range (x args)
  (and (%bound-ok x (if args (car args) '*) t)
       (%bound-ok x (if (cdr args) (cadr args) '*) nil)))

(defun %simple-storage-p (x)
  (not (or (adjustable-array-p x) (array-has-fill-pointer-p x)
           (array-displacement x))))

(defun %element-type-p (x element)
  (or (eq element '*)
      (equal (array-element-type x) (upgraded-array-element-type element))))

(defun %size-p (x size)
  (or (null size) (eq size '*) (eql (array-total-size x) size)))

;;; Non-vector arrays have already been handled by %MD-TYPEP. For a
;;; vector an integer array dimension specifier must be the rank 1.
(defun %vector-dimensions-p (x dims)
  (or (eq dims '*) (eql dims 1)
      (and (consp dims) (null (cdr dims)) (%size-p x (car dims)))))

(defun %compound-typep (x head args)
  (values
   (case head
     (or (dolist (type args nil) (when (%typep x type) (return t))))
     (and (dolist (type args t) (unless (%typep x type) (return nil))))
     (not (not (%typep x (car args))))
     (member (if (member x args) t nil))
     (eql (eql x (car args)))
     (satisfies (if (funcall (car args) x) t nil))
     ((integer) (and (typep x 'integer) (%in-range x args)))
     (rational (and (%rational-p x) (%in-range x args)))
     (real (and (%real-p x) (%in-range x args)))
     (float (and (%float-p x) (%in-range x args)))
     ((single-float short-float) (and (typep x 'single-float) (%in-range x args)))
     ((double-float long-float) (and (typep x 'double-float) (%in-range x args)))
     (mod (and (typep x '(integer 0)) (< x (car args))))
     (unsigned-byte (and (typep x '(integer 0))
                         (or (null args) (eq (car args) '*) (< (integer-length x) (+ (car args) 1)))))
     (signed-byte (and (typep x 'integer)
                       (or (null args) (eq (car args) '*) (< (integer-length x) (car args)))))
     (cons (and (consp x)
                (or (null args) (eq (car args) '*) (%typep (car x) (car args)))
                (or (null (cdr args)) (eq (cadr args) '*) (%typep (cdr x) (cadr args)))))
     (complex (and (complexp x)
                   (or (null args) (eq (car args) '*)
                       (%typep (realpart x) (upgraded-complex-part-type (car args))))))
     (function (when args (error "TYPEP cannot test a function signature"))
               (functionp x))
     (vector (and (vectorp x) (%element-type-p x (if args (car args) '*))
                  (%size-p x (cadr args))))
     ((array simple-array)
      (and (vectorp x) (or (eq head 'array) (%simple-storage-p x))
           (%element-type-p x (if args (car args) '*))
           (or (null (cdr args)) (%vector-dimensions-p x (cadr args)))))
     (simple-vector (and (simple-vector-p x) (%size-p x (car args))))
     ((string base-string simple-string simple-base-string)
      (and (%atomic-typep x head) (%size-p x (car args))))
     (bit-vector (and (bit-vector-p x) (%size-p x (car args))))
     (simple-bit-vector (and (simple-bit-vector-p x) (%size-p x (car args))))
     (otherwise (return-from %compound-typep (values nil nil))))
   t))

(defun %class-of (object)
  (when (functionp object) (setq object (%instance-storage object)))
  (cond ((%instance-p object) (%instance-class object))
        ((%meta-p object) (%meta-metaclass object))
        ((bit-vector-p object) (find-class 'bit-vector))
        ((or (simple-vector-p object) (typep object '(vector (unsigned-byte 8)))
             (typep object '(vector (unsigned-byte 16)))
             (typep object '(vector (signed-byte 16)))
             (egcl-prim:packed-vector-kind object))
         (find-class 'vector))
        ((hash-table-p object) (find-class 'hash-table))
        ((typep object 'ratio) (find-class 'ratio))
        ((typep object 'single-float) (find-class 'single-float))
        ((typep object 'double-float) (find-class 'double-float))
        ((typep object 'complex) (find-class 'complex))
        (t (let ((names (%classes object)))
             (cond ((null names) (error "No bootstrap class for object"))
                   ;; A structure's lineage ends in STRUCTURE-OBJECT.
                   ((and (cdr names) (eq (car (last names)) 'structure-object))
                    (%structure-class names))
                   (t (find-class (car names))))))))

;;; The STRUCTURE-CLASS of a DEFSTRUCT type, created when first needed,
;;; with its included structures as superclasses. LINEAGE runs from the
;;; type to STRUCTURE-OBJECT.
(defun %structure-class (lineage)
  ;; The class table itself: FIND-CLASS comes back here for a structure.
  (let ((table (%classes-table)))
    (or (%lookup-class table (car lineage) nil)
        (progn
          (unless (eq (cadr lineage) 'structure-object)
            (%structure-class (cdr lineage)))
          (%install-class table 'structure-class (car lineage) (list (cadr lineage))
                          (append lineage '(t)) nil)
          (%lookup-class table (car lineage) t)))))

;;; Bootstrap standard method combination. Method rows are immutable
;;; (qualifier function-name specializers signature) in declaration argument order.
(defun %at (items index)
  (dotimes (i index) (setf items (cdr items)))
  (car items))

;;; Units without the package library see every stream as a STREAM.
(defun %stream-kind (stream)
  (let ((classifier (%read-function '%stream-type nil)))
    (or (and classifier (funcall classifier stream)) 'stream)))

(defun %primitive-index (object)
  ;; The order also defines the slots in a unary dispatch table.
  (cond ((null object) 0)
        ((consp object) 1)
        ((stringp object) 2)
        ((symbolp object) 3)
        ((characterp object) 4)
        ((typep object 'integer) 5)
        ((typep object 'ratio) 6)
        ((typep object 'single-float) 7)
        ((typep object 'double-float) 8)
        ((complexp object) 9)
        ((simple-vector-p object) 10)
        ((and (not (functionp object)) (not (%instance-p object))
              (eq 'string-stream (%stream-kind object))) 11)))

(defun %primitive-classes (object)
  (let ((index (%primitive-index object)))
    (when index (svref (%primitive-precedences) index))))

;;; The precedence names of METACLASS. Bootstrap metaclasses record none;
;;; compute theirs once from their superclasses.
(defun %metaclass-precedence (metaclass)
  ;; Not cached in %META-PRECEDENCE: an empty one marks a bootstrap class.
  (or (%meta-precedence metaclass)
      (let ((cache (or (%read-cell '*metaclass-precedences* nil)
                       (setf *metaclass-precedences* (make-hash-table :test 'eq)))))
        (or (gethash metaclass cache)
            (setf (gethash metaclass cache)
                  (mapcar #'%meta-name (%compute-precedence metaclass)))))))

(defun %classes (object)
  (when (functionp object) (setq object (%instance-storage object)))
  (when (%instance-p object)
    (return-from %classes
      (or (%meta-precedence (%instance-class object))
          (when (%class-instance-p object 'standard-method)
            '(standard-method method standard-object)))))
  (let ((names (%primitive-classes object)))
    (when names (return-from %classes names)))
  (when (and (functionp object) (%generic-state object))
    (return-from %classes
      ;; DEFGENERIC :GENERIC-FUNCTION-CLASS may have named a subclass.
      (let* ((table (%read-cell '*generic-classes* nil))
             (class (and table (gethash object table))))
        (if class
            (%meta-precedence class)
            '(standard-generic-function generic-function egcl-mop:metaobject
              egcl-ext:funcallable-standard-object function standard-object)))))
  (when (functionp object) (return-from %classes '(function)))
  ;; A class is an instance of its metaclass, so methods on CLASS,
  ;; STANDARD-CLASS or a user metaclass apply to it.
  (when (%meta-p object)
    (return-from %classes (%metaclass-precedence (%meta-metaclass object))))
  (when (vectorp object)
    (return-from %classes
      (cond ((bit-vector-p object) '(bit-vector vector array sequence))
            ((simple-vector-p object) '(simple-vector vector array sequence))
            (t '(vector array sequence)))))
  (when (streamp object)
    (let ((kind (%stream-kind object)))
      (return-from %classes (if (eq kind 'stream) '(stream) (list kind 'stream)))))
  (when (packagep object) (return-from %classes '(package)))
  (when (hash-table-p object) (return-from %classes '(hash-table)))
  ;; Arrays of rank other than one.
  (when (arrayp object) (return-from %classes '(array)))
  (when (random-state-p object) (return-from %classes '(random-state)))
  ;; RESTART objects, so methods can specialize on them (#917).
  (when (%restart-p object) (return-from %classes '(restart)))
  (when (readtablep object) (return-from %classes '(readtable)))
  (when (pathnamep object)
    (return-from %classes (if (stringp (pathname-host object)) '(logical-pathname pathname) '(pathname))))
  (cond ((%condition-p object) (append (%condition-classes object) '(standard-object)))
        (t (or (%structure-lineage object) (%thread-classes object)))))

(defun %class-member-p (spec classes)
  (loop while classes do
    (if (eq spec (car classes)) (return-from %class-member-p t)
        (setf classes (cdr classes))))
  nil)

;;; Mutexes, condition variables and threads are built-in classes of
;;; EGCL-THREAD. TYPE-OF names them; the thread library is another unit.
(defun %thread-classes (object)
  (let ((type (type-of object)))
    (when (member type '(egcl-thread:mutex egcl-thread:condition-variable egcl-thread:thread))
      (list type))))

(defun %matches (spec object)
  (cond ((eq spec t) t)
        ((consp spec) (eql object (second spec)))
        (t (%class-member-p spec (%classes object)))))

(defun %applicable (method args)
  (let ((specs (third method)))
    (loop while specs do
      (progn
        (if (not args) (%program-error "Too few method arguments"))
        (if (not (%matches (car specs) (car args))) (return-from %applicable nil))
        (setf specs (cdr specs))
        (setf args (cdr args))))
    t))

(defun %earlier (left right args order unary-classes)
  ;; Both methods apply. Compare the first differing specializers in
  ;; argument precedence order, using the actual object's class order.
  (loop while order do
    (let* ((i (car order)) (a (%at (third left) i)) (b (%at (third right) i)))
      (if (not (eq a b))
          (if (consp a)
              (if (not (consp b)) (return-from %earlier t))
              (if (consp b) (return-from %earlier nil)
                  (let ((classes (or unary-classes (%classes (%at args i)))))
                    (loop while classes do
                      (progn
                        (if (eq (car classes) a) (return-from %earlier t))
                        (if (eq (car classes) b) (return-from %earlier nil))
                        (setf classes (cdr classes))))))))
      (setf order (cdr order))))
  nil)

(defun %insert (method sorted args order unary-classes)
  (if sorted
      (if (%earlier method (car sorted) args order unary-classes)
          (cons method sorted)
          (cons (car sorted) (%insert method (cdr sorted) args order unary-classes)))
      (list method)))

(defun %check-arguments (signature sorted tail)
  (dotimes (i (first signature)) (setf tail (cdr tail)))
  (when tail
    (unless (second signature) (%program-error "Too many method arguments"))
    (let ((keywords (not (eq (second signature) :rest)))
          (allow (eq (second signature) :allow))
          (override nil) (unknown nil))
      (dolist (method sorted)
        (case (second (fourth method))
          (:key (setf keywords t))
          (:allow (setf keywords t allow t))))
      (when keywords
        (loop while tail do
          (unless (cdr tail) (%program-error "Missing method keyword value"))
          (let ((key (car tail)))
            (unless (symbolp key) (%program-error "Method keyword must be a symbol"))
            (cond ((eq key :allow-other-keys)
                   (unless override (setf override (cdr tail))))
                  ((not (or allow (member key (third signature))
                            (some (lambda (method) (member key (third (fourth method)))) sorted)))
                   (setf unknown tail))))
          (setf tail (cddr tail)))
        (when (and unknown (not (car override)))
          (%program-error (format nil "Unknown method keyword ~S" (car unknown))))))))

(defun %excluded-receiver-p (receiver values)
  (dolist (value values)
    (when (eql receiver value) (return t))))

(defun %applicable-methods (methods args descriptor &optional profile receiver-classes)
  ;; With one required argument, every class test and ordering comparison
  ;; uses the same precedence list. A history contains only results
  ;; for which every EQL specializer missed. Check those values before
  ;; consulting a class entry, including when the value itself is NIL.
  (let* ((sorted nil) (order (cdr descriptor))
         (unary (and args order (null (cdr order))))
         (history (and profile (svref profile 14)))
         ;; A binary generic whose second specializers are all T has
         ;; the same cache key. The immutable method list owns that
         ;; proof. Recheck it on replacement and always validate the tail.
         (binary (and (cdr order) (null (cddr order)) (cdr args)
                      profile (cdr methods)
                      (or (eq methods (car history))
                          (%receiver-only-methods methods))))
         (receiver-only (or unary binary))
         (owner (and receiver-only profile (cdr methods) methods))
         (current (and owner history (eq (car history) owner) (cdr history)))
         (excluded (and current (car current)))
         (entries (and current
                       (not (and excluded (%excluded-receiver-p (car args) excluded)))
                       (cddr current)))
         (classes (and entries (or receiver-classes (%classes (car args)))))
         (known entries))
    ;; Primitive precedence lists are shared. For a rebuilt list,
    ;; compare the remaining lineage only after the class names match.
    (dolist (entry entries)
      (let ((key (car entry)))
        (when (or (eq classes key)
                  (and classes (eq (car classes) (car key))
                       (equal (cdr classes) (cdr key))))
          (%check-arguments (car descriptor) (cdr entry) (if unary (cdr args) (cddr args)))
          (return-from %applicable-methods (cdr entry)))))
    (loop while methods do
      (progn
        (when (if receiver-only
                  (let ((spec (car (third (car methods)))))
                    (cond ((eq spec t) t)
                          ((consp spec)
                           (let ((value (second spec)))
                             (cond ((eql (car args) value) (setf owner nil) t)
                                   (t (when (and owner (not current))
                                        (push value excluded))
                                      nil))))
                          (t (unless known
                               (setf classes (%classes (car args)) known t))
                             (%class-member-p spec classes))))
                  (%applicable (car methods) args))
          ;; The last row is already a singleton list. Consumers only
          ;; traverse the result, so it can share the method list's tail.
          (setf sorted (if (or sorted (cdr methods))
                           (%insert (car methods) sorted args order classes)
                           methods)))
        (setf methods (cdr methods))))
    (when sorted
      (%check-arguments (car descriptor) sorted (nthcdr (length order) args))
      ;; Publish one immutable snapshot. A concurrent replacement can
      ;; lose a sample, but cannot use rows from a different method list.
      (when (and owner classes (< (length entries) 8))
        ;; Cache a callable only when standard combination needs no
        ;; auxiliary or next method. Keep the rows for calls with a tail.
        (let ((index (%primitive-index (car args)))
              (table (second current)))
          (when (and unary index (null (fourth (car descriptor)))
                     (or (null (cdr sorted)) (eighth (car sorted)))
                     (%only-primaries-p sorted))
            (let ((new (make-array (length (%primitive-precedences)) :initial-element nil)))
              (when table
                (dotimes (i (length table)) (setf (svref new i) (svref table i))))
              ;; %OBSERVE-RECEIVER already counted this dispatch. Save
              ;; the matching key slot as a hint and retain the live
              ;; class vector so SETF FIND-CLASS can invalidate the hit.
              (let* ((classes (cdr (%class-registry)))
                     (class (svref classes index))
                     (key (loop for i from 3 to 6
                                when (eq class (svref profile i)) return i)))
                ;; The optional dispatch stub must still see the same
                ;; signature after a generic has been redefined.
                (setf (svref new index) (vector (second (car sorted)) classes key
                                             (when (plusp (first (car descriptor)))
                                               (car descriptor))
                                             (ninth (car sorted)))
                      table new))))
          (setf (svref profile 14)
                (list* owner excluded table (cons classes sorted) entries)))))
    sorted))

;;; With several required arguments and only class specializers, the
;;; applicable methods and their order depend only on the arguments'
;;; class precedence lists. Keep the last few, per method list, in the
;;; profile. Keyword arguments are still checked on every call.
(defun %cached-applicable (methods args descriptor profile &optional receiver-classes)
  (let ((order (cdr descriptor)))
    ;; A binary receiver history already proves that every second
    ;; specializer is T for this method list. Reuse its EQL exclusions
    ;; and argument validation without building a second cache key.
    (unless (and profile (cdr order) methods
                 (not (eq methods (car (svref profile 14)))))
      (return-from %cached-applicable (%applicable-methods methods args descriptor profile receiver-classes)))
    (let ((cache (svref (%profile-extra profile) 1)))
      (unless (and cache (eq (car cache) methods))
        (setf cache (list* methods (%class-only-methods-p methods) nil)
              (svref (%profile-extra profile) 1) cache))
      (unless (second cache)
        (return-from %cached-applicable (%applicable-methods methods args descriptor profile receiver-classes)))
      (let ((classes nil) (tail args))
        (dolist (i order)
          (declare (ignore i))
          (unless tail
            (return-from %cached-applicable (%applicable-methods methods args descriptor profile receiver-classes)))
          (setf classes (cons (%classes (car tail)) classes) tail (cdr tail)))
        (dolist (entry (cddr cache))
          (when (%same-rows-p (car entry) classes)
            (%check-arguments (car descriptor) (cdr entry) tail)
            (return-from %cached-applicable (cdr entry))))
        (let ((sorted (%applicable-methods methods args descriptor profile receiver-classes)))
          (when (and sorted (not (member nil classes)))
            (let ((entries (cddr cache)))
              (setf (svref (%profile-extra profile) 1)
                    (list* methods t (cons classes sorted)
                           (if (and entries (cdr entries) (cddr entries) (cdddr entries)
                                    (cddddr entries) (cdr (cddddr entries)))
                               nil entries)))))
          sorted)))))

(defun %class-only-methods-p (methods)
  (dolist (row methods t)
    (dolist (spec (third row))
      (when (consp spec) (return-from %class-only-methods-p nil)))))

(defun %select (methods qualifier)
  (let ((result nil))
    (loop while methods do
      (let ((m (car methods)))
        (if (eq (car m) qualifier) (setf result (cons (car (cdr m)) result)))
        (setf methods (cdr methods))))
    (if (eq qualifier :after) result
        (let ((forward nil))
          (loop while result do
            (progn (setf forward (cons (car result) forward)) (setf result (cdr result))))
          forward))))

(defun %run-auxiliary (methods args)
  (loop while methods do
    (progn (apply (car methods) nil args)
           (setf methods (cdr methods)))))

;;; A next method is a closure over the call's arguments, taking a list
;;; of replacement arguments or NIL, or a prebuilt next-method object:
;;; #(FUNCTION NEXT METHODS DESCRIPTOR SORTED), whose FUNCTION takes
;;; NEXT and the arguments themselves. A generic function with only
;;; required parameters gets the second kind (%STANDARD-CHAIN), and its
;;; methods pass their arguments through %CALL-NEXT-1 and kin.
(defun %call-next (next &rest replacement)
  (cond ((null next) (error "No next method"))
        ((simple-vector-p next)
         (unless replacement (error "No arguments for the next method"))
         (apply (svref next 0) (svref next 1)
                (%check-replacement (svref next 2) (svref next 3) (svref next 4) replacement)))
        (t (funcall next replacement))))

(defun %call-next-1 (next a)
  (if (simple-vector-p next) (funcall (svref next 0) (svref next 1) a) (funcall next nil)))

(defun %call-next-2 (next a b)
  (if (simple-vector-p next) (funcall (svref next 0) (svref next 1) a b) (funcall next nil)))

(defun %call-next-3 (next a b c)
  (if (simple-vector-p next) (funcall (svref next 0) (svref next 1) a b c) (funcall next nil)))

(defun %call-next-args (next &rest args)
  (if (simple-vector-p next) (apply (svref next 0) (svref next 1) args) (funcall next nil)))

;;; Standard method combination as a prebuilt chain of next-method
;;; objects for SORTED, the applicable rows, and PLAN, their
;;; #(AROUND PRIMARY BEFORE AFTER) functions: the around methods, then
;;; the auxiliary and primary methods, which %STANDARD-CORE-1 and kin
;;; run. NIL when no primary method applies.
(defun %standard-chain (methods descriptor sorted plan)
  (let ((head nil) (arity (length (cdr descriptor))))
    (when (svref plan 1)
      (dolist (fn (reverse (svref plan 1)))
        (setf head (vector fn head methods descriptor sorted)))
      (when (or (svref plan 2) (svref plan 3))
        (setf head (vector (case arity (1 #'%standard-core-1) (2 #'%standard-core-2) (t #'%standard-core-n))
                           (vector (svref plan 2) head (svref plan 3))
                           methods descriptor sorted)))
      (dolist (fn (reverse (svref plan 0)))
        (setf head (vector fn head methods descriptor sorted)))
      head)))

(defun %standard-core-1 (core a)
  (dolist (fn (svref core 0)) (funcall fn nil a))
  (let ((primary (svref core 1)))
    (multiple-value-prog1 (funcall (svref primary 0) (svref primary 1) a)
      (dolist (fn (svref core 2)) (funcall fn nil a)))))

(defun %standard-core-2 (core a b)
  (dolist (fn (svref core 0)) (funcall fn nil a b))
  (let ((primary (svref core 1)))
    (multiple-value-prog1 (funcall (svref primary 0) (svref primary 1) a b)
      (dolist (fn (svref core 2)) (funcall fn nil a b)))))

(defun %standard-core-n (core &rest args)
  (%run-auxiliary (svref core 0) args)
  (let ((primary (svref core 1)))
    (multiple-value-prog1 (apply (svref primary 0) (svref primary 1) args)
      (%run-auxiliary (svref core 2) args))))

;;; Whether a generic function's methods all take just its required
;;; arguments, so it can use prebuilt next-method objects.
(defun %required-only-p (descriptor)
  (let ((signature (car descriptor)))
    (and (eql (first signature) 0) (null (second signature)) (null (fourth signature)))))

;;; CALL-NEXT-METHOD without a next method calls NO-NEXT-METHOD with the
;;; generic function and the method CONTEXT, (NAME QUALIFIER SPECS),
;;; identifies.
(defun %missing-next-method (context &rest args)
  (let* ((name (first context))
         (generic (and (fboundp name) (fdefinition name)))
         (state (and generic (%generic-state generic)))
         (row (and state (third context)
                   (find-if (lambda (row) (and (equal (first row) (second context))
                                               (%same-specializers-p (third row) (third context))))
                            (car state)))))
    (if (fboundp 'no-next-method)
        (apply 'no-next-method generic (and row (%row-method row)) args)
        (error "No next method"))))

(defun %check-replacement (methods descriptor sorted replacement)
  (let ((new (%applicable-methods methods replacement descriptor)))
    (loop while sorted do
      (progn
        (if (not (eq (car sorted) (car new))) (error "Changed applicable methods"))
        (setf sorted (cdr sorted))
        (setf new (cdr new))))
    (if new (error "Changed applicable methods")))
  replacement)

(defun %append-method-results (name sorted order args)
  ;; %SELECT returns a fresh list, so reversing it leaves the applicable
  ;; methods intact for replacement-argument checks in around methods.
  (let ((functions (%select sorted 'append)) (parts nil))
    (unless functions (error "No APPEND method for ~A" name))
    (when (eq order :most-specific-last) (setf functions (nreverse functions)))
    (dolist (fn functions)
      (push (apply fn nil args) parts))
    (apply #'append (nreverse parts))))

(defun %only-primaries-p (rows)
  (loop while rows do
    (unless (eq (caar rows) :primary) (return-from %only-primaries-p nil))
    (setf rows (cdr rows)))
  t)

;; Standard combination with no auxiliary methods can walk the sorted
;; rows directly. Keep the complete ordering for replacement checks,
;; even when a next method captures its continuation and calls it later.
(defun %invoke-primaries (methods descriptor sorted rows args)
  ;; Only a compiled body proven to ignore argument zero carries the
  ;; eighth field. Older and dynamically attached methods default to NIL.
  (let ((next (when (and (cdr rows) (not (eighth (car rows))))
                (lambda (replacement)
                  (%invoke-primaries methods descriptor sorted (cdr rows)
                                     (if replacement
                                         (%check-replacement methods descriptor sorted replacement)
                                         args))))))
    (apply (second (car rows)) next args)))

(defun %invoke-chain (name methods descriptor sorted chain around args &optional plan)
  (when (and (null chain) (fourth (car descriptor)))
    (return-from %invoke-chain
      (%append-method-results name sorted (fourth (car descriptor)) args)))
  (if chain
      (let ((next
              (if (if around t (cdr chain))
                  (lambda (replacement)
                    (%invoke-chain name methods descriptor sorted (cdr chain) around
                                   (if replacement
                                       (%check-replacement methods descriptor sorted replacement)
                                       args)
                                   plan)))))
        (apply (car chain) next args))
      (let ((primary (if plan (svref plan 1) (%select sorted :primary))))
        (if (not primary) (error "No primary method for ~A" name))
        (%run-auxiliary (if plan (svref plan 2) (%select sorted :before)) args)
        (multiple-value-prog1
            (%invoke-chain name methods descriptor sorted primary nil args plan)
          (%run-auxiliary (if plan (svref plan 3) (%select sorted :after)) args)))))

;;; Standard method combination of SORTED, the applicable rows most
;;; specific first: #(AROUND PRIMARY BEFORE AFTER CHAIN) method
;;; functions, in calling order, and the %STANDARD-CHAIN made from them
;;; when first needed. Computed once per row list and kept in the profile,
;;; which retires it with the generic's method list.
;;; Caches kept beside a receiver profile, whose native reader lines
;;; require exactly 16 slots: #(combination-plans applicable-by-classes).
(declaim (special *profile-extras*))

(defun %profile-extra (profile)
  (let ((table (or (%read-cell '*profile-extras* nil)
                   (setf *profile-extras*
                         (make-hash-table :test 'eq :weakness :key :synchronized t)))))
    (or (gethash profile table)
        (setf (gethash profile table) (vector nil nil)))))

(defun %clear-profile-extra (profile)
  (let ((table (%read-cell '*profile-extras* nil)))
    (when table (remhash profile table))))

(defun %standard-plan (profile sorted)
  (let ((cached (and profile (svref (%profile-extra profile) 0))))
    ;; Only a history hit returns the same row list again; otherwise
    ;; compare the rows.
    (loop while cached do
      (when (or (eq (car (car cached)) sorted) (%same-rows-p (car (car cached)) sorted))
        (return-from %standard-plan (cdr (car cached))))
      (setf cached (cdr cached)))
    (let ((plan (vector (%select sorted :around) (%select sorted :primary)
                        (%select sorted :before) (%select sorted :after) nil)))
      (when profile
        (let ((old (svref (%profile-extra profile) 0)))
          (setf (svref (%profile-extra profile) 0)
                (cons (cons sorted plan) (if (and old (cdr old) (cddr old) (cdddr old)) nil old)))))
      plan)))

;; Keep four receiver classes per method set. Store class identities in
;; traced slots. A replacement method list starts a fresh profile.
;; 0 holds the method list, 1 and 2 the total and distinct counts,
;; 3..6 class keys, 7..10 hit counts, 11..12 validated cache lines and
;; 13 the method-list generation, 14 the unary method history and its
;; EQL exclusions, 15 additional reader offsets for unary dispatch
;; or a guarded primitive pair, generated writer or weak function key
;; for binary dispatch. Native reader lines require exactly these
;; 16 slots, so %PROFILE-EXTRA keeps standard combination plans by row
;; list and applicable methods by argument classes beside it. A line is an immutable #(class function offset
;; methods) published with one store, so a caller running in parallel
;; with a writer never pairs one class with another's function or slot.
;; Keys and counts are statistics; concurrent updates may be lost.
;;; A class was redefined: its instances' layout and every class's
;;; precedence may have changed. Retire each profile's cached lines,
;;; offsets and histories, as a replaced method list would.
(defun %flush-dispatch-caches ()
  (let ((table (%read-cell '*receiver-profiles* nil)))
    (when table
      (maphash (lambda (name profile)
                 (declare (ignore name))
                 (setf (svref profile 11) nil (svref profile 12) nil
                       (svref profile 14) nil (svref profile 15) nil
                       (svref profile 0) nil)
                 (%clear-profile-extra profile))
               table)))
  (setf *effective-methods* nil)
  nil)

(defun %receiver-profile (name)
  (let ((table (%read-cell '*receiver-profiles* nil)))
    (when table (gethash name table))))

(defun %install-receiver-profile (name shared)
  ;; Recheck under the writer lock. Live generic entries retain the
  ;; winning vector by identity, including across method replacement.
  (let ((old (%read-cell '*receiver-profiles* nil)))
    (or (and old (gethash name old))
        ;; Readers may still hold OLD. Detach the table on insertion,
        ;; preserving all the profile vectors, and publish only once
        ;; growth and rehashing are complete. EQUAL joins SETF names.
        (let ((table (cond ((null old) (make-hash-table :test 'equal))
                           (shared (%copy-compiler-table old))
                           (t old)))
              ;; EMIT-PRIMARY-LINE expects exactly 16 slots.
              (profile (vector nil 0 0 nil nil nil nil 0 0 0 0 nil nil nil nil nil)))
          (setf (gethash name table) profile)
          (unless (eq table old) (setf *receiver-profiles* table))
          profile))))

(defun %new-receiver-profile (name)
  ;; Keep the closure and its captured NAME off the hit path. Key the
  ;; lock by the symbol so creation of the first table is protected too.
  (if (%live-team-p)
      (%call-with-lock '*receiver-profiles* (lambda () (%install-receiver-profile name t)))
      (%install-receiver-profile name nil)))

(defun %ensure-receiver-profile (name)
  (let ((table (%read-cell '*receiver-profiles* nil)))
    (or (and table (gethash name table)) (%new-receiver-profile name))))

(defun %observe-receiver (profile methods receiver &optional receiver-classes)
  ;; The live entry roots this same profile in its literal pool. Keep
  ;; its identity stable across method replacement and saved callers.
  (unless (eq methods (aref profile 0))
    (setf (aref profile 11) nil (aref profile 12) nil
          (aref profile 13) (1+ (or (aref profile 13) 0))
          (aref profile 14) nil (aref profile 15) nil
          (aref profile 0) methods (aref profile 1) 0 (aref profile 2) 0)
    (%clear-profile-extra profile)
    (dotimes (i 4)
      (setf (aref profile (+ 3 i)) nil (aref profile (+ 7 i)) 0)))
  (incf (aref profile 1))
  (when (eq (car receiver-classes) 'function)
    (let ((class (find-class 'function nil)))
      (return-from %observe-receiver (when class (%observe-class profile class)))))
  (let ((class (if (%instance-p receiver) (%instance-class receiver)
                   (let ((index (%primitive-index receiver)))
                     (if index
                         (or (svref (cdr (%class-registry)) index)
                             (find-class (%profile-class-name (%primitive-precedences) index) nil))
                         (ignore-errors (%class-of receiver)))))))
    (when class (%observe-class profile class))))

(defun %observe-class (profile class)
  (dotimes (i 4)
    (let ((key (svref profile (+ 3 i))))
      (when (or (null key) (eq key class))
        (unless key
          (setf (svref profile (+ 3 i)) class)
          (incf (svref profile 2)))
        ;; Offer the first two keys for validation only at the threshold.
        (return (when (= (incf (svref profile (+ 7 i))) 32) i))))))

(defun %generic-receiver-profile-count (name)
  (let ((p (%receiver-profile name))) (if p (aref p 1) 0)))

(defun %generic-receiver-profile-distinct-count (name)
  (let ((p (%receiver-profile name))) (if p (aref p 2) 0)))

(defun %generic-receiver-profile (name)
  (let ((p (%receiver-profile name)) (rows nil))
    (when p
      (dotimes (i (min 4 (aref p 2)))
        (let ((class (aref p (+ 3 i))))
          (when class (push (list (class-name class) (aref p (+ 7 i))) rows)))))
    (nreverse rows)))

(defun %receiver-only-methods (methods)
  ;; A competing EQL or second-argument specializer can become
  ;; applicable without changing the receiver class.
  (dolist (row methods t)
    (let ((specs (third row)))
      (unless (and (eq (car row) :primary) (symbolp (first specs))
                   (or (null (cdr specs)) (eq (second specs) t)))
        (return nil)))))

(defun %resolve-primary (name generation bin ordinal)
  ;; Resolve on the mutator. Numeric observations are hints. Installation
  ;; and execution must still guard the actual binding, methods and class.
  (let* ((p (%receiver-profile name))
         (state (and p (fboundp name) (%generic-state (fdefinition name))))
         (methods (car state))
         (line (and methods (<= 0 bin) (< bin 2) (svref p (+ 11 bin)))))
    (when (and line (eql generation (svref p 13))
               (eq methods (svref p 0)) (eq methods (svref line 3))
               (%receiver-only-methods methods))
      (let ((class (svref line 0)) (fn (svref line 1)))
        (when (and (eq class (svref p (+ 3 bin)))
                   (eq class (%find-class (class-name class) nil))
                   (functionp fn) (eq fn (second (nth ordinal methods))))
          line)))))

(defun %generic-method-profile (name)
  ;; Only direct primary lines have an exact target. Never export a
  ;; class, closure, cache line or methods list to a background worker.
  (let ((p (%receiver-profile name)) (rows nil))
    (when p
      (dotimes (bin 2)
        (let ((line (svref p (+ 11 bin))) (generation (svref p 13)))
          (when line
            (let ((ordinal (position (svref line 1) (svref line 3)
                                     :key #'second :test #'eq)))
              (when (and ordinal (eq line (%resolve-primary name generation bin ordinal)))
                (push (list (class-name (svref line 0)) generation bin ordinal
                            (svref p (+ 7 bin))) rows)))))))
    (nreverse rows)))

(defun %class-pair-methods (methods)
  ;; Check even the rows that failed to match on the training call.
  (dolist (row methods t)
    (let ((specs (third row)))
      (unless (and (eq (car row) :primary) (= 2 (length specs))
                   (symbolp (first specs)) (symbolp (second specs)))
        (return nil)))))

(defun %lookup-class-entry (class entries)
  ;; The caller excludes NIL, so empty keys can never match. Keep these
  ;; comparisons straight-line for the bootstrap compiler. Test the highest
  ;; key first so its bounds check covers every later key and payload.
  ;; Two direct entries in the caller plus fourteen here bound the history at 16.
  (cond
    ((eq class (svref entries 27)) (svref entries 26))
    ((eq class (svref entries 25)) (svref entries 24))
    ((eq class (svref entries 23)) (svref entries 22))
    ((eq class (svref entries 21)) (svref entries 20))
    ((eq class (svref entries 19)) (svref entries 18))
    ((eq class (svref entries 17)) (svref entries 16))
    ((eq class (svref entries 15)) (svref entries 14))
    ((eq class (svref entries 13)) (svref entries 12))
    ((eq class (svref entries 11)) (svref entries 10))
    ((eq class (svref entries 9)) (svref entries 8))
    ((eq class (svref entries 7)) (svref entries 6))
    ((eq class (svref entries 5)) (svref entries 4))
    ((eq class (svref entries 3)) (svref entries 2))
    ((eq class (svref entries 1)) (svref entries 0))
    (t nil)))

(defun %extend-class-history (class payload history)
  ;; The final word counts occupied words. Publish a fresh snapshot
  ;; so a lookup sees both the key and its validated payload together.
  (let ((count (if history (svref history 28) 0)))
    (if (= count 28)
        history
        (let ((new (make-array 29 :initial-element nil)))
          (dotimes (i count)
            (let ((j (- 27 i))) (setf (svref new j) (svref history j))))
          (setf (svref new (- 27 count)) class
                (svref new (- 26 count)) payload
                (svref new 28) (+ count 2))
          new))))

;; Linked generics need not have a resident name table. Keep the name
;; supplied by dispatch, but only for the callable that failed.
(declaim (special *missing-method-context*))

;;; The standard method of NO-APPLICABLE-METHOD (CLHS 7.6.6).
(defun %standard-no-applicable-method (next generic-function &rest arguments)
  (declare (ignore next))
  (let* ((context (and (boundp '*missing-method-context*) *missing-method-context*))
         (names (%read-cell '*generic-names* nil))
         (name (if (and context (eq generic-function (car context)))
                   (cdr context)
                   (and names (gethash generic-function names)))))
    ;; An early specializer mismatch can hide an arity error. Keep user
    ;; NO-APPLICABLE-METHOD handlers in control, and distinguish the error
    ;; when the standard method must report it.
    (let ((state (%generic-state generic-function)))
      (when state
        (let ((required (length (cddr state))) (supplied (length arguments))
              (signature (second state)))
          (when (< supplied required) (%program-error "Too few method arguments"))
          (when (and (null (second signature)) (> supplied (+ required (first signature))))
            (%program-error "Too many method arguments")))))
    (error "No applicable method for ~S with arguments ~S" (or name generic-function) arguments)))

;;; No method applies to ARGS: call NO-APPLICABLE-METHOD, whose methods
;;; may return the call's values. Through its symbol, so the MOP unit
;;; links before the generic's entry exists.
(defun %no-method-applies (name args)
  (if (and (fboundp 'no-applicable-method) (fboundp name))
      (let* ((fn (fdefinition name))
             (*missing-method-context* (cons fn name)))
        (apply 'no-applicable-method fn args))
      (error "No applicable method for ~A" name)))

(defun %select-secondary (cache class a b name methods descriptor history)
  (let* ((args (list a b))
         (sorted (%applicable-methods methods args descriptor)))
    (cond ((null sorted) (%no-method-applies name args))
          ((cdr sorted) (%invoke-chain name methods descriptor sorted nil t args))
          (t
           (let ((fn (second (car sorted))))
             (when class
               (if (car cache)
                   (setf (cdr cache) (%extend-class-history class fn history))
                   (setf (car cache) (cons class fn))))
             (funcall fn nil a b))))))

(defun %secondary-miss (cache class a b name methods descriptor)
  ;; Keep full applicability and the wider history out of the two
  ;; common paths. Both fields point to immutable snapshots.
  (let* ((history (cdr cache))
         (hit (and class history (%lookup-class-entry class history))))
    (when hit (return-from %secondary-miss (funcall hit nil a b)))
    (%select-secondary cache class a b name methods descriptor history)))

(defun %second-dispatch (name methods descriptor key primary)
  ;; The outer entry guards method-list identity and the first exact
  ;; class. This closure is private to that pair of guards. Its callers
  ;; already counted the receiver, including on a second-class miss.
  (let ((cache (cons nil nil)))
    (lambda (next a b)
      (declare (ignore next))
      (let ((class (when (%instance-p b) (%instance-class b))) (entry (car cache)))
        (cond ((eq class key) (funcall primary nil a b))
              ((and entry (eq class (car entry))) (funcall (cdr entry) nil a b))
              (t (%secondary-miss cache class a b name methods descriptor)))))))

(defun %cache-selected-primary (name methods descriptor profile index sorted a b)
  ;; Both the single-method shortcut and general selection have proved
  ;; that just one primary applies to these exact arguments.
  ;; A primitive key denotes a stable precedence, not merely the
  ;; profiling class (VECTOR also covers other specialized arrays).
  (when (and (cdr methods) (= (length (third (car sorted))) 2)
             (null (fourth (car descriptor))) (%class-pair-methods methods))
    (let ((left (%primitive-index a)) (right (%primitive-index b)))
      (when (and left right)
        (setf (svref profile 15)
              (vector methods left (unless (%receiver-only-methods methods) right)
                      (second (car sorted)))))))
  (cond ((%receiver-only-methods methods)
         (%cache-primary profile sorted a index methods))
        ((and (%instance-p a) (%instance-p b) (%class-pair-methods methods))
         (setf (svref profile (+ 11 index))
               (vector (%instance-class a)
                       (%second-dispatch name methods descriptor (%instance-class b)
                                         (second (car sorted)))
                       nil methods)))))

(defun %primitive-primary-entry (profile methods a)
  ;; Dispatch directly by primitive type. Method replacement invalidates
  ;; the table. EQL hits and unknown types still require full selection.
  (let ((history (svref profile 14)))
    (when (and history (eq methods (car history)) (third history)
               (not (and (second history) (%excluded-receiver-p a (second history)))))
      (let* ((index (%primitive-index a))
             (entry (and index (svref (third history) index))))
        (when entry
          ;; A hit already classified A. Read the live class slot and
          ;; fall back if SETF FIND-CLASS or method replacement invalidated it.
          (let ((class (svref (svref entry 1) index)) (key (svref entry 2)))
            (if (and class (eq methods (svref profile 0)))
                (progn
                  (incf (svref profile 1))
                  (if (and key (eq class (svref profile key)))
                      (incf (svref profile (+ 4 key)))
                      (%observe-class profile class)))
                (%observe-receiver profile methods a)))
          entry)))))

(defun %dispatch (name state args profile)
  (when (consp (fourth (car (cdr state))))
    (return-from %dispatch (%combined-dispatch name state args)))
  (let* ((methods (car state)) (descriptor (cdr state))
         ;; A callable may wrap an instance or be a generic itself.
         ;; Use its actual precedence for both profiling and lookup.
         (receiver-classes (and args (functionp (car args)) (%classes (car args))))
         (index (when (and args name)
                  (%observe-receiver (or profile (%ensure-receiver-profile name))
                                     methods (car args) receiver-classes))))
    ;; A single primary invoked with exactly its required arguments
    ;; needs neither keyword processing nor a next-method chain. Read
    ;; the current row on every invocation, including after replacement.
    (when (and args methods (null (cdr methods)) (eq (caar methods) :primary))
      (let* ((row (car methods)) (specs (third row)))
        (when (and specs (%matches (car specs) (car args)))
          (cond ((and (null (cdr specs)) (null (cdr args)))
                 (return-from %dispatch (funcall (second row) nil (car args))))
                ((and (cdr specs) (cdr args) (null (cddr specs)) (null (cddr args))
                      (%matches (second specs) (second args)))
                 (return-from %dispatch (funcall (second row) nil (car args) (second args))))))))
    (let ((sorted (%cached-applicable methods args descriptor profile receiver-classes)))
      (if (not sorted) (return-from %dispatch (%no-method-applies name args)))
      ;; An ordinary function has stable precedence, but FUNCTIONP alone
      ;; would also admit generics and funcallable instances. Cache the
      ;; exact callable weakly so its captured environment can die.
      (when (and profile index (< index 2) (eq (car receiver-classes) 'function)
                 (null (cdr receiver-classes)) (cdr args) (null (cddr args))
                 (= (length (third (car sorted))) 2)
                 (null (fourth (car descriptor))) (%receiver-only-methods methods)
                 (or (null (cdr sorted)) (eighth (car sorted))))
        (let ((key (egcl-prim:weak-reference (cons nil nil) (car args))))
          (when key
            (setf (svref profile 15)
                  (vector methods :function key (second (car sorted)) index)))))
      ;; Applicability and keyword checks are complete. A lone primary
      ;; has no next method and no auxiliary lists to construct.
      (if (and (null (cdr sorted)) (eq (caar sorted) :primary))
          (progn
            (when (and profile index (< index 2) (cdr methods)
                       (<= (length args) 2)
                       (= (length args) (length (third (car sorted)))))
              (%cache-selected-primary name methods descriptor profile index
                                       sorted (car args) (second args)))
            (apply (second (car sorted)) nil args))
          (progn
            (when (and profile (%required-only-p descriptor))
              (let ((chain (%sorted-chain profile methods descriptor sorted)))
                (unless (eq chain :none)
                  (when (and index (< index 2))
                    (%cache-chain profile index methods chain args))
                  (return-from %dispatch (apply (svref chain 0) (svref chain 1) args)))))
            (if (and (null (fourth (car descriptor))) (%only-primaries-p sorted))
                (%invoke-primaries methods descriptor sorted sorted args)
                (let ((plan (%standard-plan profile sorted)))
                  (%invoke-chain name methods descriptor sorted (svref plan 0) t args plan))))))))

;;; The prebuilt chain of next-method objects for SORTED, or :NONE.
(defun %sorted-chain (profile methods descriptor sorted)
  (let ((plan (%standard-plan profile sorted)))
    (or (svref plan 4)
        (setf (svref plan 4) (or (%standard-chain methods descriptor sorted plan) :none)))))

;;; A standard instance receiver of a unary or binary generic whose
;;; methods specialize only the first argument, on classes: every
;;; instance of its class has the same CHAIN. Its receiver profile line
;;; then calls it directly.
(defun %cache-chain (profile index methods chain args)
  (let ((receiver (car args)) (binary (cdr args)))
    (when (and (%instance-p receiver) (null (cddr args))
               (= (length args) (length (third (car methods))))
               (dolist (row methods t)
                 (let ((specs (third row)))
                   (unless (and (symbolp (first specs)) (or (not binary) (eq (second specs) t)))
                     (return nil)))))
      (setf (svref profile (+ 11 index))
            (vector (%instance-class receiver)
                    (if binary
                        (lambda (next a b)
                          (declare (ignore next))
                          (funcall (svref chain 0) (svref chain 1) a b))
                        (lambda (next a)
                          (declare (ignore next))
                          (funcall (svref chain 0) (svref chain 1) a)))
                    nil methods)))))

(defun %dispatch-optional (name state a b profile)
  ;; Only the unary entry calls this helper. Check the live signature
  ;; before skipping argument validation. A miss profiles in %DISPATCH.
  (let ((methods (car state)) (signature (cadr state)))
    (when (and (plusp (first signature)) (null (fourth signature))
               (cddr state) (null (cdddr state)))
      (let ((entry (%primitive-primary-entry profile methods a)))
        (when entry
          ;; SUPPLIED-PRIMARY-FORWARDER proved that with B supplied the
          ;; entire method forwards A and B unchanged. Resolve the symbol
          ;; on every hit so redefinition and FMAKUNBOUND take effect.
          (let ((target (and (eq signature (svref entry 3)) (svref entry 4))))
            (return-from %dispatch-optional
              (if target (funcall target a b) (funcall (svref entry 0) nil a b))))))))
  (%dispatch name state (list a b) profile))

(defun %receiver-class (object)
  (when (%instance-p object) (%instance-class object)))

(defun %cache-primary (profile methods receiver index &optional (identity methods))
  ;; Called only after a successful singleton match. A profile key alone
  ;; is insufficient because failed calls also contribute to the counts.
  ;; IDENTITY is the generic's method list, which callers compare.
  (let ((specs (third (car methods))) (class (%receiver-class receiver)))
    (when (and class (< index 2) (symbolp (car specs))
               (or (null (cdr specs)) (eq t (second specs))))
      ;; Only generated accessors carry a slot name. Shared slots live
      ;; outside the instance vector and keep their ordinary method.
      (let ((reader (and (null (cdr specs)) (sixth (car methods)))))
        (setf (aref profile (+ 11 index))
              (vector class (second (car methods))
                      (and reader (%reader-offset class receiver reader))
                      identity))))))

;;; The offset a cached reader of slot NAME may read in any instance of
;;; CLASS, or NIL. A redefined class can have obsolete instances, which
;;; the cache does not update first: only a slot at the same offset in
;;; every layout since qualifies, and only while the standard methods
;;; alone would update an instance, which leave that slot as it is.
(defun %reader-offset (class receiver name)
  (let ((layout (%meta-layout class)))
    (if (null layout)
        (%slot-offset (%instance-fields receiver) name)
        (let ((offset (%names-offset name (loop for slot in (%meta-slots class)
                                                 unless (fourth slot) collect (car slot)))))
          (when (and offset (%standard-update-only-p))
            (loop while layout do
              (unless (eql offset (%names-offset name (third layout))) (return-from %reader-offset nil))
              (setf layout (fourth layout)))
            offset)))))

(defun %names-offset (name names)
  (let ((offset 1))
    (dolist (n names nil)
      (when (eq n name) (return offset))
      (setf offset (+ offset 2)))))

;;; Whether UPDATE-INSTANCE-FOR-REDEFINED-CLASS and SHARED-INITIALIZE
;;; have only their standard methods. Adding a method to either drops
;;; cached offsets (%NOTE-UPDATE-METHODS).
(defun %standard-update-only-p ()
  (let ((update (and (fboundp 'update-instance-for-redefined-class)
                     (%generic-state (fdefinition 'update-instance-for-redefined-class)))))
    (and update (null (cdr (car update)))
         (null (cdr (car (%shared-initialization-state)))))))

(defun %note-update-methods (state)
  (when (or (eq state (%shared-initialization-state))
            (and (fboundp 'update-instance-for-redefined-class)
                 (eq state (%generic-state (fdefinition 'update-instance-for-redefined-class)))))
    (%flush-dispatch-caches)))

(defun %remember-reader (profile row receiver)
  ;; The two direct keys already have dedicated offsets. Only a
  ;; generated reader for a physical instance slot can enter here.
  (let ((class (%receiver-class receiver)))
    (when (and class (not (eq class (svref profile 3)))
               (not (eq class (svref profile 4)))
               (symbolp (car (third row))) (sixth row))
      (let ((offset (%reader-offset class receiver (sixth row))))
        (when offset
          (setf (svref profile 15)
                (%extend-class-history class offset (svref profile 15))))))))

(defun %select-unary (name state a profile methods)
  ;; Keep applicability and profile installation out of a reader hit's frame.
  (when (consp (fourth (car (cdr state))))
    (return-from %select-unary (%combined-dispatch name state (list a))))
  (when (and methods (null (cdr methods)) (eq (caar methods) :primary)
             (%matches (car (third (car methods))) a))
    (let ((index (%observe-receiver profile methods a)))
      (when index (%cache-primary profile methods a index))
      (when (> (svref profile 2) 2) (%remember-reader profile (car methods) a)))
    (return-from %select-unary (funcall (second (car methods)) nil a)))
  (let ((entry (%primitive-primary-entry profile methods a)))
    (when entry
      (return-from %select-unary (funcall (svref entry 0) nil a))))
  (%dispatch name state (list a) profile))

;; Older callers omit CLASS. A supplied NIL is a known non-instance.
;; Check method identity again before trusting any cached offset.
(defun %dispatch-one (name state a profile &optional (class (%receiver-class a)))
  ;; A hit needs an offset %SELECT-UNARY cached, which it never does for
  ;; a non-standard method combination. Keep the hit path's frame small.
  (let* ((methods (car state)) (history (svref profile 15))
         (offset (and history class (eq methods (svref profile 0))
                      (%lookup-class-entry class history))))
    (when offset
      ;; The profile reports only its first four keys. Count every hit
      ;; once and update the two remaining visible per-class counters.
      (incf (svref profile 1))
      (cond ((eq class (svref profile 5)) (incf (svref profile 9)))
            ((eq class (svref profile 6)) (incf (svref profile 10))))
      (let ((value (svref (%instance-fields a) offset)))
        (return-from %dispatch-one
          (if (eq value '%unbound) (funcall (second (car methods)) nil a) value))))
    (%select-unary name state a profile methods)))

(defun %cache-writer (profile methods signature index value object)
  ;; Only a single generated primary with an unspecialized new value
  ;; qualifies. Obsolete instances and shared slots need the method.
  (let ((class (%receiver-class object)) (slot (sixth (car methods))))
    (when (and class slot (null (fourth signature)) (eq (first (third (car methods))) t)
               (null (%meta-layout class)) (null (%meta-shared class)))
      (let ((offset (%slot-offset (%instance-fields object) slot)))
        (when offset
          (setf (svref profile 15)
                ;; Only writer lines have six fields. The native probe
                ;; checks both the method list and the generic signature.
                (vector methods :writer class offset (when (typep value 'fixnum) index)
                        signature)))))))

(defun %dispatch-two (name state a b profile)
  (when (consp (fourth (car (cdr state))))
    (return-from %dispatch-two (%combined-dispatch name state (list a b))))
  (let ((methods (car state)) (pair (svref profile 15)))
    (when (and pair (eq (svref pair 1) :writer))
      (when (and (eq methods (svref pair 0)) (eq methods (svref profile 0))
                 (eq (cadr state) (svref pair 5)) (%instance-p b)
                 (eq (%instance-class b) (svref pair 2))
                 (null (%meta-layout (svref pair 2))))
        ;; The value remains the profiled argument even though dispatch
        ;; depends only on the object. Keep other classes observable.
        (if (and (svref pair 4) (typep a 'fixnum))
            (progn (incf (svref profile 1)) (incf (svref profile (+ 7 (svref pair 4)))))
            (%observe-receiver profile methods a))
        (return-from %dispatch-two
          (setf (svref (%instance-fields b) (svref pair 3)) a)))
      (setf pair nil))
    (when (and pair (eq (svref pair 1) :function))
      (when (and (eq methods (svref pair 0)) (eq methods (svref profile 0))
                 (null (fourth (cadr state))) (functionp a)
                 (eq a (egcl-prim:weak-reference (svref pair 2))))
        (incf (svref profile 1))
        (incf (svref profile (+ 7 (svref pair 4))))
        (return-from %dispatch-two (funcall (svref pair 3) nil a b)))
      (setf pair nil))
    (when (and pair (eq methods (svref pair 0))
               (null (fourth (cadr state)))
               (eql (svref pair 1) (%primitive-index a))
               ;; NIL marks a method set with only T in position two.
               (or (null (svref pair 2)) (eql (svref pair 2) (%primitive-index b))))
      ;; The hit proved the receiver index. Observe the current class
      ;; without traversing the primitive type tests a second time.
      (let ((class (svref (cdr (%class-registry)) (svref pair 1))))
        (if (and class (eq methods (svref profile 0)))
            (progn (incf (svref profile 1)) (%observe-class profile class))
            (%observe-receiver profile methods a)))
      (return-from %dispatch-two (funcall (svref pair 3) nil a b)))
    (when (and methods (null (cdr methods)) (eq (caar methods) :primary)
               (%matches (car (third (car methods))) a)
               (%matches (second (third (car methods))) b))
      (let ((index (%observe-receiver profile methods a)))
        (when (and index (< index 2))
          (if (sixth (car methods))
              (%cache-writer profile methods (cadr state) index a b)
              (%cache-selected-primary name methods (cdr state) profile index methods a b))))
      (return-from %dispatch-two (funcall (second (car methods)) nil a b)))
    (%dispatch name state (list a b) profile)))
;;; Method combinations other than STANDARD (CLHS 7.6.6). A generic
;;; function's signature names its combination as
;;; (:COMBINATION NAME . OPTIONS). The combination's function takes the
;;; generic function, its applicable methods most specific first and the
;;; options, and returns the effective method form. CALL-METHOD and
;;; MAKE-METHOD in that form are replaced by calls through a vector of
;;; method functions; the form is evaluated once into a function and
;;; cached per generic function for that exact list of methods.
(declaim (special *method-combinations* *effective-methods*))

(defun %define-method-combination (name function)
  (unless (%read-cell '*method-combinations* nil)
    (setf *method-combinations* (make-hash-table :test 'eq)))
  (setf (gethash name *method-combinations*) function)
  ;; Effective methods built by an older definition are stale.
  (setf *effective-methods* nil)
  name)

(defun %method-combination-expander (name)
  (let ((table (%read-cell '*method-combinations* nil)))
    (or (and table (gethash name table))
        (when (member name '(+ and append list max min nconc or progn))
          ;; APPEND consumes only the primary value even for one method.
          (let ((function (%short-combination name name (not (member name '(list append))))))
            (%define-method-combination name function)
            function))
        (error "Undefined method combination ~S" name))))

;;; The short form (CLHS DEFINE-METHOD-COMBINATION): :AROUND methods, then
;;; the primary methods qualified with NAME, combined by OPERATOR.
(defun %call-method-forms (methods)
  (let ((forms nil))
    (loop while methods do
      (setf forms (cons (list 'call-method (car methods)) forms) methods (cdr methods)))
    (nreverse forms)))

(defun %short-combination (name operator single-identity)
  (lambda (generic methods options)
    (declare (ignore generic))
    (let ((order (if options (car options) :most-specific-first))
          (around nil) (primary nil))
      (when (or (cdr options) (not (member order '(:most-specific-first :most-specific-last))))
        (error "Invalid options ~S for method combination ~S" options name))
      (dolist (method methods)
        (let ((qualifiers (method-qualifiers method)))
          (cond ((equal qualifiers '(:around)) (push method around))
                ((equal qualifiers (list name)) (push method primary))
                (t (invalid-method-error method "Qualifiers ~S are not valid for the ~S method combination"
                                         qualifiers name)))))
      (setf around (nreverse around))
      (when (eq order :most-specific-first) (setf primary (nreverse primary)))
      (unless primary (error "No primary method for the ~S method combination" name))
      (let ((form (if (and single-identity (null (cdr primary)))
                      (list 'call-method (car primary))
                      (cons operator (%call-method-forms primary)))))
        (if around
            (list 'call-method (car around) (append (cdr around) (list (list 'make-method form))))
            form)))))

;;; Divide METHODS, most specific first, among the long form's groups.
;;; Each group is (PATTERNS PREDICATE ORDER REQUIRED NAME); a method joins
;;; the first group it matches. Returns the lists in group order.
(defun %qualifiers-match (qualifiers pattern)
  (cond ((eq pattern '*) t)
        ((null pattern) (null qualifiers))
        ((atom pattern) nil)
        ((atom qualifiers) nil)
        ((or (eq (car pattern) '*) (equal (car pattern) (car qualifiers)))
         (%qualifiers-match (cdr qualifiers) (cdr pattern)))))

(defun %group-methods (methods groups)
  (let ((lists (mapcar (lambda (group) (declare (ignore group)) nil) groups)))
    (dolist (method methods)
      (let ((qualifiers (method-qualifiers method)) (placed nil))
        (do ((g groups (cdr g)) (cell lists (cdr cell))) ((or placed (null g)))
          (let ((group (car g)))
            (when (if (second group)
                      (funcall (second group) qualifiers)
                      (dolist (pattern (first group))
                        (when (%qualifiers-match qualifiers pattern) (return t))))
              (setf (car cell) (cons method (car cell)))
              (setf placed t))))
        (unless placed
          (invalid-method-error method "Qualifiers ~S match no method group" qualifiers))))
    (do ((g groups (cdr g)) (cell lists (cdr cell))) ((null g))
      (let ((group (car g)))
        (when (and (fourth group) (null (car cell)))
          (error "No applicable method in the required method group ~S" (fifth group)))
        ;; Each list was built in reverse: most specific last.
        (unless (eq (third group) :most-specific-last)
          (setf (car cell) (nreverse (car cell))))))
    lists))

;;; The variable that holds the generic function's arguments in an
;;; effective method. :ARGUMENTS forms name it through this function.
(defun %effective-arguments (&optional gf section index key init supplied)
  (unless gf (return-from %effective-arguments '%em-args))
  (let* ((state (%generic-state gf))
         (required (length (cddr state)))
         (optional (first (second state)))
         (rest (list 'nthcdr (+ required optional) '%em-args)))
    (case section
      (&whole '%em-args)
      (:required (when (< index required) (list 'nth index '%em-args)))
      (&optional
       (if (< index optional)
           (let ((tail (list 'nthcdr (+ required index) '%em-args)))
             (if supplied (list 'not (list 'null tail))
                 (list 'if tail (list 'car tail) init)))
           (unless supplied init)))
      (&rest rest)
      (&key
       (let ((missing (gensym)) (value (gensym)))
         `(let ((,value (getf ,rest ',key ',missing)))
            (if (eq ,value ',missing) ,(unless supplied init) ,(if supplied t value)))))
      (&aux init))))

(defun %row-method (row)
  (or (fifth row) (%method-object (first row) (second row) (third row) (fourth row))))

(defun %effective-next (nexts args)
  (when nexts
    (lambda (replacement)
      (%effective-call (car nexts) (cdr nexts) (or replacement args)))))

;;; A callable is (:METHOD . BODY) or (:MADE . FUNCTION-OF-ARGUMENTS).
(defun %effective-call (callable nexts args)
  (if (eq (car callable) :made)
      (funcall (cdr callable) args)
      (apply (cdr callable) (%effective-next nexts args) args)))

;;; Replace CALL-METHOD and MAKE-METHOD in FORM. FNS collects the method
;;; bodies in reverse; slot 0 of the final vector is %EFFECTIVE-CALL.
(defun %effective-form (form fns-cell)
  (labels ((callable (m)
             (cond ((and (consp m) (eq (car m) 'make-method))
                    (list 'cons :made (list 'lambda '(%em-args) '(declare (ignorable %em-args))
                                            (walk (second m)))))
                   ((%class-instance-p m 'standard-method)
                    (let ((index (length (car fns-cell))))
                      (setf (car fns-cell) (cons (cons :method (svref (%method-fields m) 1)) (car fns-cell)))
                      (list 'svref '%em-fns (1+ index))))
                   (t (error "Invalid method ~S in CALL-METHOD" m))))
           (walk (x)
             (cond ((atom x) x)
                   ((eq (car x) 'quote) x)
                   ((eq (car x) 'call-method)
                    (list 'funcall '(svref %em-fns 0) (callable (second x))
                          (cons 'list (mapcar #'callable (third x))) '%em-args))
                   ((eq (car x) 'make-method)
                    (list 'funcall (list 'cdr (callable x)) '%em-args))
                   (t (let ((out nil))
                        (loop while (consp x) do (push (walk (car x)) out) (setf x (cdr x)))
                        (let ((result x))
                          (dolist (item out) (setf result (cons item result)))
                          result))))))
    (walk form)))

(defun %effective-method (name state sorted)
  (let* ((combination (fourth (car (cdr state))))
         (function (%method-combination-expander (second combination)))
         (generic (and (fboundp name) (fdefinition name)))
         (form (funcall function generic (mapcar #'%row-method sorted) (cddr combination)))
         (fns-cell (list nil))
         (body (%effective-form form fns-cell))
         (code (funcall 'eval (list 'lambda '(%em-fns %em-args)
                                    '(declare (ignorable %em-fns %em-args)) body)))
         (fns (coerce (cons #'%effective-call (reverse (car fns-cell))) 'simple-vector)))
    (lambda (args) (funcall code fns args))))

(defun %same-rows-p (a b)
  (loop (cond ((and (null a) (null b)) (return t))
              ((or (null a) (null b) (not (eq (car a) (car b)))) (return nil)))
        (setf a (cdr a) b (cdr b))))

(defun %cached-effective-method (entries sorted combination)
  ;; DEFGENERIC may change the combination without replacing any rows.
  (dolist (entry entries)
    (when (and (eq (first entry) combination) (%same-rows-p (second entry) sorted))
      (return (cddr entry)))))

(defun %combined-dispatch (name state args)
  (let ((sorted (%applicable-methods (car state) args (cdr state))))
    (unless sorted (return-from %combined-dispatch (%no-method-applies name args)))
    (unless (%read-cell '*effective-methods* nil)
      (setf *effective-methods* (make-hash-table :test 'equal)))
    (let* ((table *effective-methods*)
           (entries (gethash name table))
           (combination (fourth (second state)))
           (hit (%cached-effective-method entries sorted combination)))
      (unless hit
        (setf hit (%effective-method name state sorted))
        ;; Keep a bounded number of method sets per generic function.
        (setf (gethash name table)
              (cons (list* combination sorted hit) (if (< (length entries) 32) entries nil))))
      (funcall hit args))))
