;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Bootstrap class identities. The host supplies the translation from
;;; syntax names to target symbols. Native calls use identity translation.
(defstruct (%meta (:constructor %new-meta (name)) (:copier nil))
  name metaclass parents precedence direct-slots slots shared (field-count 0) defaults pending waiters
  ;; The class's own slots, as an instance of a user metaclass, and the
  ;; DEFCLASS options that metaclass was given.
  fields options
  ;; NIL until the class is redefined incompatibly or its instances are
  ;; made obsolete. Then a fresh token that ends each current instance's
  ;; fields; an instance whose fields lack it is obsolete (CLHS 4.3.6).
  layout
  ;; MAKE-INSTANCE's plan for this class, valid for one class generation
  ;; and one set of INITIALIZE-INSTANCE methods.
  plan)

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
                 (method-combination built-in-class t)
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

;;; Whether META or a superclass is TARGET, or is named TARGET when
;;; BY-NAME. Visit each superclass once, so a lattice of diamonds takes
;;; time linear in its size.
(defun %some-superclass (meta target by-name)
  (let ((seen nil) (stack (list meta)))
    (loop while stack do
      (let ((class (car stack)))
        (setf stack (cdr stack))
        (unless (member class seen)
          (when (eq target (if by-name (%meta-name class) class))
            (return-from %some-superclass t))
          (setf seen (cons class seen))
          (dolist (parent (%meta-parents class)) (setf stack (cons parent stack))))))
    nil))

(defun %inherits-name (meta name)
  ;; A user class records the names of its superclasses, as FIND-CLASS
  ;; knows them. Bootstrap and forward-referenced classes record none.
  (let ((order (%meta-precedence meta)))
    (cond ((eq (%meta-name meta) name) t)
          (order (loop (cond ((null order) (return nil))
                             ((eq (car order) name) (return t)))
                       (setf order (cdr order))))
          (t (%some-superclass meta name t)))))

(defun %subclass-p (child parent)
  ;; A name may have been reassigned since CHILD was defined. Test
  ;; class objects by identity, including ancestors of detached classes.
  (or (eq child parent)
      (and (member parent (%meta-parents child)) t)
      (%some-superclass child parent nil)))

(defun %class-instance-p (object name)
  #+egcl
  (when (functionp object)
    (when (eq name 'function) (return-from %class-instance-p t))
    (setq object (%instance-storage object)))
  (cond ((%instance-p object) (%inherits-name (%instance-class object) name))
        #+egcl
        ((%condition-p object)
         (or (eq name 'standard-object) (not (null (member name (%condition-classes object))))))
        ((%meta-p object) (%inherits-name (%meta-metaclass object) name))
        #+egcl
        ;; Its class may be a subclass, from :GENERIC-FUNCTION-CLASS.
        ((and (functionp object) (%generic-state object))
         (%inherits-name (%class-of object) name))
        ;; A DEFSTRUCT instance, once its STRUCTURE-CLASS exists.
        #+egcl
        ((%structure-lineage object) (not (null (member name (%structure-lineage object)))))))

(defun %class-name (class)
  #-egcl (%meta-name class)
  #+egcl
  (multiple-value-bind (state standard) (%class-name-state)
    (if (and standard (eq (car state) standard) (%meta-p class))
        (%meta-name class)
        (%dispatch 'class-name state (list class) nil))))

(defun %lookup-class (table name errorp)
  (or (gethash name table) (when errorp (error "No class named ~S" name))))

;;; Direct slot rows contain the name, initarg aliases and an optional
;;; zero-argument initializer and a shared flag. The most specific
;;; direct slot selects storage. Only its defining class owns the cell.
(defun %install-class (table metaclass name bases order slots &optional defaults)
  #+egcl (%note-class-change)
  (let* ((binding (gethash name table))
         ;; SETF CLASS-NAME leaves the old FIND-CLASS binding intact.
         (existing (and binding (eq (%meta-name binding) name) binding))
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
        ;; Bootstrap classes cannot be redefined.
        (unless (%meta-precedence old) (error "Incompatible class redefinition: ~S" name))
        (return-from %install-class
          (%redefine-class table old metaclass bases order slots defaults))))
    (setf (%meta-metaclass class) (%lookup-class table metaclass t)
          (%meta-parents class) (mapcar (lambda (base) (%lookup-class table base t)) bases)
          (%meta-precedence class) order
          (%meta-direct-slots class) slots
          (%meta-defaults class) defaults)
    (when old
      (setf effective (%effective-slot-rows table class nil))
      (setf (%meta-direct-slots old) slots
            (%meta-defaults old) defaults)
      (dolist (row effective)
        (setf (car (cddr (assoc (car row) (%meta-slots old)))) (third row)))
      (return-from %install-class old))
    (%layout-class table class nil)
    (setf (%meta-pending class) nil
          (gethash name table) class)))

;;; The effective slot rows (NAME INITARGS INITFUNCTION CELL) of CLASS from
;;; its precedence list, most specific direct slot first, adding each
;;; shared row to %META-SHARED and counting local fields. A slot CLASS
;;; itself shares keeps its cell from RETAINED, the old shared rows.
(defun %effective-slot-rows (table class retained)
  (let ((name (%meta-name class)) (effective nil))
    (dolist (base (%meta-precedence class))
      (dolist (slot (if (eq base name) (%meta-direct-slots class)
                        (%meta-direct-slots (%lookup-class table base t))))
        (let ((row (assoc (car slot) effective)))
          (unless row
            (let ((cell (when (fourth slot)
                          (if (eq base name)
                              (or (fourth (assoc (car slot) retained))
                                  (vector (car slot) '%unbound))
                              (fourth (assoc (car slot) (%meta-slots (%lookup-class table base t))))))))
              (setf row (list (car slot) nil nil cell))
              (if cell
                  (setf (%meta-shared class) (cons row (%meta-shared class)))
                  (setf (%meta-field-count class) (+ 2 (%meta-field-count class))))
              (push row effective)))
          (setf (car (cdr row)) (append (second row) (second slot)))
          (unless (third row) (setf (car (cddr row)) (third slot))))))
    effective))

;;; Compute CLASS's slots and storage afresh. RETAINED is its previous
;;; %META-SHARED: a user metaclass's protocol row and the cells of shared
;;; slots it still defines keep their identity and value.
(defun %layout-class (table class retained)
  (setf (%meta-shared class) nil (%meta-field-count class) 0)
  (let ((effective (%effective-slot-rows table class retained)))
    ;; Merge inherited initforms before evaluating each new shared
    ;; slot once. An inherited cell can already be explicitly unbound.
    (dolist (slot (%meta-direct-slots class))
      (when (fourth slot)
        (let ((row (assoc (car slot) effective)))
          (when (and (third row) (not (assoc (car slot) retained)))
            (setf (svref (fourth row) 1) (funcall (third row)))))))
    (when (and retained (%protocol-class-p retained))
      (push (car retained) (%meta-shared class)))
    (setf (%meta-slots class) (nreverse effective))))

;;; DEFCLASS changed the slots or superclasses of CLASS (CLHS 4.3.6): keep
;;; its identity, lay it and its subclasses out again and make their
;;; instances obsolete. Each instance is updated when next accessed.
(defun %redefine-class (table class metaclass bases order slots defaults)
  (let ((retained (%own-shared-rows class))
        (old-shared (%meta-shared class)) (old-slots (%meta-slots class)))
    (setf (%meta-metaclass class) (%lookup-class table metaclass t)
          (%meta-parents class) (mapcar (lambda (base) (%lookup-class table base t)) bases)
          (%meta-precedence class) order
          (%meta-direct-slots class) slots
          (%meta-defaults class) defaults)
    (%layout-class table class retained)
    (%make-class-obsolete class old-shared old-slots))
  ;; Superclasses before subclasses: a precedence list is longer than
  ;; that of each of its superclasses.
  (let ((name (%meta-name class)) (subclasses nil))
    (maphash (lambda (key sub)
               (when (and (eq key (%meta-name sub)) (not (eq sub class))
                          (%meta-precedence sub) (not (%meta-pending sub))
                          (member name (%meta-precedence sub)))
                 (push sub subclasses)))
             table)
    (dolist (sub (sort subclasses #'< :key (lambda (sub) (length (%meta-precedence sub)))))
      #+egcl
      (setf (%meta-precedence sub) (mapcar #'%meta-name (%compute-precedence sub)))
      (let ((old-shared (%meta-shared sub)) (old-slots (%meta-slots sub)))
        (%layout-class table sub (%own-shared-rows sub))
        (%make-class-obsolete sub old-shared old-slots))))
  class)

;;; The rows of %META-SHARED that CLASS owns: the protocol row of a user
;;; metaclass and the cells of the shared slots it defines directly.
(defun %own-shared-rows (class)
  (let ((out nil))
    (dolist (row (%meta-shared class) (nreverse out))
      (let ((direct (assoc (car row) (%meta-direct-slots class))))
        (when (or (eq (car row) '%mop-protocol) (and direct (fourth direct)))
          (push row out))))))

;;; MAKE-INSTANCES-OBSOLETE: every existing instance is updated on its
;;; next access. Cached slot offsets and dispatch results are dropped.
;;; The new layout token is (NAME SHARED NAMES PREVIOUS): the shared slot
;;; rows and local slot names, in field order, of the layout it replaces,
;;; and that layout's token. An instance whose fields end in PREVIOUS (or
;;; in no token, for the first) was made with that layout.
(defun %make-class-obsolete (class &optional (shared (%meta-shared class)) (slots (%meta-slots class)))
  #+egcl (%note-class-change)
  (setf (%meta-layout class)
        (list (%meta-name class) shared
              (loop for slot in slots unless (fourth slot) collect (car slot))
              (%meta-layout class)))
  #+egcl (%flush-dispatch-caches)
  class)

;;; A new fields vector for CLASS, ending in its layout token if it has one.
(defun %new-fields (class)
  (let ((layout (%meta-layout class)) (count (%meta-field-count class)))
    (if layout
        (let ((fields (make-array (+ count 1))))
          (setf (svref fields count) layout)
          fields)
        (make-array count))))

;;; The class whose slots OBJECT holds: a class's own slots are those of
;;; its metaclass.
(defun %slots-class (object)
  (if (%meta-p object) (%meta-metaclass object) (%instance-class object)))

;;; Whether FIELDS were made with LAYOUT, a class's current layout token.
(defun %fields-current-p (fields layout)
  (or (null layout)
      (let ((n (length fields))) (and (oddp n) (eq (svref fields (- n 1)) layout)))))

;;; The fields of the standard instance OBJECT, updated first if its class
;;; was redefined since they were made.
(defun %live-fields (object)
  (let ((fields (%instance-fields object)))
    (if (%fields-current-p fields (%meta-layout (%instance-class object)))
        fields
        (%update-obsolete-instance object fields))))

;;; The slots of CLASS as an instance of its user metaclass, updated
;;; first, like an instance's, if the metaclass was redefined since.
(defun %live-class-fields (class)
  (let ((fields (%meta-fields class)))
    (if (%fields-current-p fields (%meta-layout (%meta-metaclass class)))
        fields
        (%update-obsolete-instance class fields))))

;;; The shared slot rows of the layout OLD, an instance's fields, was made
;;; with (CLHS 4.3.6.1 retains their values in local slots).
(defun %old-shared-rows (class old)
  (let* ((n (length old))
         (token (and (oddp n) (svref old (- n 1))))
         (layout (%meta-layout class)))
    (loop while (and layout (not (eq (fourth layout) token)))
          do (setf layout (fourth layout)))
    (second layout)))

;;; Local slots both layouts have keep their values, as do slots the old
;;; layout shared and the new one has locally. The added ones, and the
;;; discarded ones with their values, go to
;;; UPDATE-INSTANCE-FOR-REDEFINED-CLASS, which initializes the added ones.
(defun %update-obsolete-instance (object old)
  (let* ((class (%slots-class object))
         (old-shared (%old-shared-rows class old))
         (new (%new-fields class)) (added nil) (discarded nil) (plist nil) (i 0))
    (dolist (slot (%meta-slots class))
      (unless (fourth slot)
        (let* ((offset (%slot-offset old (car slot)))
               (cell (and (not offset) (fourth (assoc (car slot) old-shared)))))
          (setf (svref new i) (car slot)
                (svref new (+ i 1)) (cond (offset (svref old offset))
                                          (cell (svref cell 1))
                                          (t '%unbound)))
          (unless (or offset cell) (push (car slot) added))
          (setf i (+ i 2)))))
    (loop for j from 0 below (- (length old) 1) by 2
          for name = (svref old j)
          unless (%slot-offset new name)
            do (push name discarded)
               (unless (eq (svref old (+ j 1)) '%unbound)
                 (setf plist (list* name (svref old (+ j 1)) plist))))
    (if (%meta-p object) (setf (%meta-fields object) new) (setf (%instance-fields object) new))
    (setf added (nreverse added) discarded (nreverse discarded))
    #+egcl
    (if (fboundp 'update-instance-for-redefined-class)
        (funcall 'update-instance-for-redefined-class object added discarded plist)
        (%standard-update-for-redefined-class object added))
    #-egcl (%standard-update-for-redefined-class object added)
    new))

;;; The standard UPDATE-INSTANCE-FOR-REDEFINED-CLASS: SHARED-INITIALIZE
;;; of the added slots with INITARGS, so each added slot takes its initform.
(defun %standard-update-for-redefined-class (object added &optional initargs)
  #+egcl (when (fboundp 'shared-initialize)
           (return-from %standard-update-for-redefined-class
             (%run-shared-initialize object added initargs)))
  (let ((storage #+egcl (%instance-storage object) #-egcl object))
    (dolist (slot (%meta-slots (%slots-class storage)))
      (let ((supplied (loop for tail on initargs by #'cddr
                            when (member (car tail) (second slot)) return (cdr tail))))
        (cond (supplied (%write-slot object (car slot) (car supplied)))
              ((and (member (car slot) added) (third slot) (not (fourth slot))
                    (not (%slot-boundp object (car slot))))
               (%write-slot object (car slot) (funcall (third slot)))))))
    object))

(defun %slot-fields (object name)
  #+egcl (when (functionp object) (setq object (%instance-storage object)))
  (cond ((%instance-p object)
         (let ((shared (%meta-shared (%instance-class object))))
           (or (and shared (fourth (assoc name shared))) (%live-fields object))))
        ;; A class holds the slots its metaclass defines.
        ((and (%meta-p object) (%meta-fields object))
         (let ((shared (%meta-shared (%meta-metaclass object))))
           (or (and shared (fourth (assoc name shared))) (%live-class-fields object))))
        ;; A class whose metaclass adds no slots holds none.
        ((%meta-p object) #())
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
  (when (functionp object) (setq object (%instance-storage object)))
  #+egcl
  (when (%class-state-slot object name) (return-from %slot-exists-p t))
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (%meta-p object))
    (return-from %slot-exists-p (not (null (%structure-slot object name nil)))))
  (not (null (%slot-offset (%slot-fields object name) name))))

(defun %required-offset (fields name)
  (or (%slot-offset fields name) (error "Missing slot ~S" name)))

;;; OBJECT has no slot NAME: SLOT-MISSING decides (CLHS 7.7). OPERATION is
;;; SLOT-VALUE, SETF, SLOT-BOUNDP or SLOT-MAKUNBOUND; the caller returns
;;; what that operation does.
(defun %call-slot-missing (object name operation &optional new-value)
  #+egcl
  (when (fboundp 'slot-missing)
    (return-from %call-slot-missing
      (if (eq operation 'setf)
          (funcall 'slot-missing (class-of object) object name operation new-value)
          (funcall 'slot-missing (class-of object) object name operation))))
  #-egcl (declare (ignore operation new-value))
  (error "Missing slot ~S" name))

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
  (let ((row (%class-state-slot object name)))
    (when row (return-from %raw-slot-boundp (nth-value 1 (%class-state-value object row)))))
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (when (%structure-slot object name t) (return-from %raw-slot-boundp t)))
  (let* ((fields (%slot-fields object name)) (offset (%slot-offset fields name)))
    (if offset
        (not (eq (svref fields offset) '%unbound))
        (and (%call-slot-missing object name 'slot-boundp) t))))

(defun %slot-value (object name)
  #+egcl
  (when (%instance-p object)
    (let ((shared (%meta-shared (%instance-class object))))
      (unless shared
        (let* ((fields (%live-fields object))
               (offset (%slot-offset fields name))
               (value (if offset (svref fields offset) '%missing)))
          (return-from %slot-value
            (cond ((eq value '%unbound) (values (slot-unbound (class-of object) object name)))
                  ((eq value '%missing) (values (%call-slot-missing object name 'slot-value)))
                  (t value)))))
      (when (%protocol-class-p shared)
        (multiple-value-bind (class slotd) (%mop-slot-access object name)
          (when class
            (return-from %slot-value
              (funcall 'egcl-mop:slot-value-using-class class object slotd)))))))
  (%raw-slot-value object name))

;;; SLOT-VALUE at a call site with a constant slot name. CELL holds
;;; (KEY . OFFSET) from the last standard instance read there: KEY is the
;;; class's layout token, or the class itself while it has none. A class
;;; with class slots or a user metaclass has no line, and an obsolete
;;; instance takes the general path, which updates it.
#+egcl
(defun %slot-value-at (object name cell)
  (when (%instance-p object)
    (let ((class (%instance-class object)))
      (unless (%meta-shared class)
        (let ((key (or (%meta-layout class) class))
              (fields (%instance-fields object))
              (line (%read-cell cell nil)))
          (if (and line (eq (car line) key) (or (eq key class) (%current-fields-p class fields)))
              (let ((value (svref fields (cdr line))))
                (unless (eq value '%unbound) (return-from %slot-value-at value)))
              (when (%current-fields-p class fields)
                (let ((offset (%slot-offset fields name)))
                  (when offset (set cell (cons key offset))))))))))
  (%slot-value object name))

;;; (SETF SLOT-VALUE) at a call site with a constant slot name, with a
;;; CELL as %SLOT-VALUE-AT keeps it.
#+egcl
(defun %write-slot-at (object name value cell)
  (when (%instance-p object)
    (let ((class (%instance-class object)))
      (unless (%meta-shared class)
        (let ((key (or (%meta-layout class) class))
              (fields (%instance-fields object))
              (line (%read-cell cell nil)))
          (if (and line (eq (car line) key) (or (eq key class) (%current-fields-p class fields)))
              (return-from %write-slot-at (setf (svref fields (cdr line)) value))
              (when (%current-fields-p class fields)
                (let ((offset (%slot-offset fields name)))
                  (when offset (set cell (cons key offset))))))))))
  (%write-slot object name value))

;;; Whether FIELDS has CLASS's current layout.
(defun %current-fields-p (class fields)
  (let ((layout (%meta-layout class)))
    (or (null layout)
        (let ((n (length fields))) (and (oddp n) (eq (svref fields (- n 1)) layout))))))

(defun %raw-slot-value (object name)
  #+egcl
  (let ((row (%class-state-slot object name)))
    (when row
      (multiple-value-bind (value boundp) (%class-state-value object row)
        (return-from %raw-slot-value
          (if boundp value (values (slot-unbound (class-of object) object name)))))))
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (let ((slot (%structure-slot object name t)))
      (when slot (return-from %raw-slot-value (funcall (second slot) object)))))
  (let* ((fields (%slot-fields object name))
         (offset (%slot-offset fields name))
         (value (if offset (svref fields offset) '%missing)))
    (cond ((eq value '%unbound) (values (slot-unbound (class-of object) object name)))
          ((eq value '%missing) (values (%call-slot-missing object name 'slot-value)))
          (t value))))

(defun %write-slot (object name value)
  #+egcl
  (when (%instance-p object)
    (let ((shared (%meta-shared (%instance-class object))))
      (unless shared
        (let* ((fields (%live-fields object)) (offset (%slot-offset fields name)))
          (return-from %write-slot
            (if offset
                (setf (svref fields offset) value)
                (progn (%call-slot-missing object name 'setf value) value)))))
      (when (%protocol-class-p shared)
        (multiple-value-bind (class slotd) (%mop-slot-access object name)
          (when class
            (return-from %write-slot
              (funcall (fdefinition '(setf egcl-mop:slot-value-using-class))
                       value class object slotd)))))))
  (%raw-write-slot object name value))

(defun %raw-write-slot (object name value)
  #+egcl
  (when (%class-state-slot object name) (%class-state-error object name))
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (let ((slot (%structure-slot object name t)))
      (when slot
        (unless (third slot) (error "Read-only structure slot ~S" name))
        (return-from %raw-write-slot (funcall (fdefinition (third slot)) value object)))))
  (let* ((fields (%slot-fields object name)) (offset (%slot-offset fields name)))
    (if offset
        (setf (svref fields offset) value)
        (progn (%call-slot-missing object name 'setf value) value))))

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
  (when (%class-state-slot object name) (%class-state-error object name))
  #+egcl
  (unless (or (%instance-p object) (%condition-p object) (functionp object))
    (when (%structure-slot object name t) (error "Cannot unbind structure slot ~S" name)))
  (if (%slot-offset (%slot-fields object name) name)
      (%raw-write-slot object name '%unbound)
      (%call-slot-missing object name 'slot-makunbound))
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
        (fields (%new-fields class))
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

(defun %precedence-classes (table class)
  ;; The first entry always denotes CLASS, even after its name is
  ;; removed from the table or assigned to a different class.
  (let ((names (%meta-precedence class)))
    (when names
      (cons class (mapcar (lambda (name) (%lookup-class table name t)) (cdr names))))))

(defun %defaulted-initargs (table class args)
  ;; A user metaclass computes its classes' defaults (AMOP).
  #+egcl
  (when (and (%meta-shared class) (%protocol-class-p (%meta-shared class))
             (fboundp 'egcl-mop:compute-default-initargs))
    (return-from %defaulted-initargs (%protocol-default-initargs class args)))
  ;; Walk the current definitions in precedence order, so redefining
  ;; a superclass also updates defaults for existing subclasses.
  (let ((missing nil))
    (dolist (base (%precedence-classes table class))
      (dolist (row (%meta-defaults base))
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
  #+egcl
  (when (fboundp 'update-instance-for-different-class)
    ;; CLHS 7.2: copy the retained slots, then let
    ;; UPDATE-INSTANCE-FOR-DIFFERENT-CLASS initialize the rest from a copy
    ;; of the instance with its old class and slots.
    (%check-change-initargs object class args)
    (let* ((previous (%new-instance (%instance-class object) (%live-fields object)))
           (fields (%initialize-fields class nil object t)))
      (setf (%instance-class object) class
            (%instance-fields object) fields)
      (apply 'update-instance-for-different-class previous object args)
      (return-from %change-instance-class object)))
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
