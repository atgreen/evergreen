;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Each definition has its own identity. Records use the ordinary map
;; tree, while deftype instances only expose their declared fields.
(defstruct (native-class (:constructor native-class (name parent &optional keys primitive)))
  name parent keys primitive mutable direct)
(defstruct (typed-instance (:constructor typed-instance (class slots))) class slots)
(defstruct (reified (:constructor reified (class functions &optional metadata)))
  class functions metadata)

;; Class tokens describe native values. Names like String enable portable
;; source tests and protocol extensions without loading host JVM classes.
(defparameter *classes* (make-hash-table :test 'equal))
(defun builtin-class (name) (gethash name *classes*))

(setf (gethash "Object" *classes*) (native-class "Object" nil))
(dolist (name '("Number" "String" "Boolean" "Character" "Keyword" "Symbol"
                "Vector" "Map" "Set" "List" "Seq" "Function" "Class" "Var"
                "Atom" "Ref" "Agent" "Future" "Promise" "Delay"))
  (setf (gethash name *classes*) (native-class name (builtin-class "Object"))))
(dolist (name '("Byte" "Short" "Long" "BigInt" "BigInteger" "BigDecimal" "Ratio" "Float" "Double"))
  (setf (gethash name *classes*) (native-class name (builtin-class "Number"))))

(setf (gethash "LazySeq" *classes*) (native-class "LazySeq" (builtin-class "Seq")))

(loop for (name kind) in '(("Integer" :int) ("Long" :long) ("Byte" :byte) ("Short" :short)
                           ("Double" :double) ("Float" :float) ("Boolean" :boolean) ("Character" :char))
      do (setf (gethash (concatenate 'string name "/TYPE") *classes*)
               (native-class (string-downcase (symbol-name kind)) nil nil kind)))

(defun component-kind (class)
  (unless (native-class-p class) (error "expected an array component class"))
  (if (eq class (builtin-class "Object")) :object
      (or (native-class-primitive class) class)))

;; Intern descriptors by component identity. String[] is an Object[],
;; whereas int[] is an Object but cannot hold arbitrary references.
(defvar *array-classes* (make-hash-table :test 'eq))
(defvar *array-class-lock* (egcl-thread:make-mutex :recursive t))

(defun array-class (kind)
  (egcl-thread:with-mutex (*array-class-lock*)
    (or (gethash kind *array-classes*)
        (let* ((typed (native-class-p kind))
               (name (cond (typed (native-class-name kind))
                           ((eq kind :object) "Object")
                           (t (string-downcase (symbol-name kind)))))
               (parent (if typed (array-class (component-kind (native-class-parent kind)))
                           (builtin-class "Object"))))
          (setf (gethash kind *array-classes*)
                (native-class (concatenate 'string name "[]") parent))))))

(defun value-class (x)
  (cond ((null x) nil)
        ((typed-instance-p x) (typed-instance-class x))
        ((reified-p x) (reified-class x))
        ((native-array-p x) (array-class (native-array-kind x)))
        ((record-type-of x))
        (t (builtin-class
            (cond ((stringp x) "String") ((characterp x) "Character")
                  ((member x '(:true :false)) "Boolean")
                  ((small-int-p x) (if (eq (small-int-kind x) :byte) "Byte" "Short"))
                  ((typep x '(signed-byte 64)) "Long")
                  ((and (big-int-p x) (not (big-int-tagged x))) "BigInteger")
                  ((or (integerp x) (big-int-p x)) "BigInt")
                  ((decimal-p x) "BigDecimal")
                  ((rationalp x) "Ratio") ((typep x 'single-float) "Float") ((floatp x) "Double")
                  ((keyword-value-p x) "Keyword") ((name-p x) "Symbol")
                  ((pvec-p x) "Vector") ((pmap-p x) (if (pmap-set-p x) "Set" "Map"))
                  ((persistent-list-p x) "List") ((deferred-p x) "LazySeq") ((seq-p x) "Seq")
                  ((consp x) "Var") ((functionp x) "Function")
                  ((atomic-ref-p x) "Atom") ((tx-ref-p x) "Ref") ((agent-p x) "Agent")
                  ((completion-p x) (if (completion-future-p x) "Future" "Promise"))
                  ((delayed-p x) "Delay")
                  ((native-class-p x) "Class") (t "Object"))))))

(defun instance-of (class value)
  (unless (native-class-p class) (error "expected a class"))
  (loop for current = (value-class value) then (native-class-parent current)
        while current when (eq current class) return :true
        finally (return :false)))

(defun record-entries (map fn)
  (let ((keys (native-class-keys (pmap-record map))))
    (dolist (key keys) (funcall fn key (lookup map key)))
    (when (> (pmap-size map) (length keys))
      (each-tree-entry map (lambda (k v) (unless (member k keys) (funcall fn k v)))))))

(defun record-from-values (class values)
  (let ((map (pmap 0 nil nil nil class)) (keys (native-class-keys class)))
    (unless (= (length keys) (length values))
      (error "~A expects ~D fields" (native-class-name class) (length keys)))
    (loop for key in keys for value in values do (setf map (map-put map key value)))
    map))

(defun record-from-map (class source)
  (let ((map (or source (map-literal))))
    (unless (and (pmap-p map) (not (pmap-set-p map))) (error "record factory expects a map"))
    (when (ordered-p (pmap-root map))
      (setf map (seq-into (map-literal) map)))
    (dolist (key (native-class-keys class))
      (unless (entry-at map key (value-hash key)) (setf map (map-put map key nil))))
    (pmap (pmap-size map) (pmap-root map) nil nil class)))

(defun construct-record (class values)
  ;; The dotted constructor accepts metadata and an extension map after
  ;; the declared fields. The positional factory only accepts fields.
  (let ((n (length (native-class-keys class))))
    (if (= (length values) (+ n 2))
        (let ((record (record-from-values class (subseq values 0 n)))
              (extra (nth (1+ n) values)))
          (when extra
            (unless (and (pmap-p extra) (not (pmap-set-p extra)))
              (error "expected a record extension map"))
            (each-entry extra (lambda (key value)
                                (unless (member key (native-class-keys class))
                                  (setf record (map-put record key value))))))
          (with-meta record (nth n values)))
        (record-from-values class values))))

(defun publish-name (name value &optional doc)
  (let* ((key (qualify name))
         (cell (or (gethash key *vars*) (setf (gethash key *vars*) (list nil key)))))
    (setf (car cell) value (cddr cell) (when doc (list (map-literal (keyword-name "doc") doc))))
    (remhash key *macros*)))

(defun construct-type (class values)
  (unless (= (length values) (length (native-class-keys class)))
    (error "~A expects ~D fields" (native-class-name class) (length (native-class-keys class))))
  (let ((slots (coerce values 'simple-vector)))
    (loop for key in (native-class-keys class) for i from 0
          when (member key (native-class-mutable class))
            do (setf (svref slots i) (volatile-ref (svref slots i))))
    (typed-instance class slots)))

(defun instance-slot (object key)
  (if (typed-instance-p object)
      (svref (typed-instance-slots object)
             (position key (native-class-keys (typed-instance-class object))))
      (lookup object key)))

(defun public-field (object key)
  (let ((class (or (record-type-of object)
                   (and (typed-instance-p object) (typed-instance-class object)))))
    (unless (and class (member key (native-class-keys class))
                 (not (member key (native-class-mutable class))))
      (error "no public field ~A" key))
    (instance-slot object key)))

(defun install-type (node args record-p)
  (unless (>= (length args) 2) (fail node "expected type name and fields"))
  (let* ((name (symbol-name (identifier (first args))))
         (fields (bindings (second args)))
         (keys (loop for field in fields
                     collect (keyword-name (symbol-name (identifier field)))))
         (class (native-class (concatenate 'string *namespace* "." name) (builtin-class "Object") keys))
         (constructor (if record-p (lambda (&rest values) (record-from-values class values))
                          (lambda (&rest values) (construct-type class values))))
         (groups (cddr args)))
    (when (find #\/ name) (fail node "expected unqualified type name"))
    (unless (= (length keys) (length (remove-duplicates keys))) (fail node "duplicate field"))
    (loop for field in fields for key in keys for m = (form-metadata field)
          when (or (eq :true (lookup m (keyword-name "volatile-mutable")))
                   (eq :true (lookup m (keyword-name "unsynchronized-mutable"))))
            do (when record-p (fail field "record fields must be immutable"))
               (push key (native-class-mutable class)))
    ;; Native definitions are already loaded with their namespace.
    (when (and groups (eq (form-value (car groups)) (keyword-name "load-ns")))
      (unless (cdr groups) (fail node "missing :load-ns value"))
      (setf groups (cddr groups)))
    ;; Methods can construct another instance of their own type.
    ;; Keep the constructor cells private until the methods compile.
    (let* ((bindings (list (list class (qualify name))
                           (list (if record-p (lambda (&rest values) (construct-record class values))
                                     constructor)
                                 (qualify (concatenate 'string name ".")))
                           (list constructor (qualify (concatenate 'string "->" name))))))
      (when record-p
        (push (list (lambda (map) (record-from-map class map))
                    (qualify (concatenate 'string "map->" name))) bindings))
      (let ((*pending-definitions* (mapcar #'list bindings)))
        (extend-groups class groups nil :owner class))
      (dolist (cell bindings)
        (setf (gethash (second cell) *vars*) cell)
        (remhash (second cell) *macros*)))
    class))

(defun record-type-of (x)
  (and (pmap-p x) (pmap-record x)))

(defun record-procedures (bind)
  (funcall bind "record?" (lambda (x) (if (record-type-of x) :true :false)))
  (funcall bind "map?" (lambda (x) (if (and (pmap-p x) (not (pmap-set-p x))) :true :false)))
  (maphash (lambda (name class) (funcall bind name class)) *classes*)
  (funcall bind "clojure.lang.LazySeq" (builtin-class "LazySeq"))
  (funcall bind "clojure.lang.Delay" (builtin-class "Delay"))
  (funcall bind "clojure.lang.BigInt" (builtin-class "BigInt"))
  (funcall bind "java.math.BigInteger" (builtin-class "BigInteger"))
  (funcall bind "type" (lambda (x)
                         (let ((tag (lookup (metadata x) (keyword-name "type"))))
                           (if (member tag '(nil :false)) (value-class x) tag))))
  (funcall bind "class" #'value-class)
  (funcall bind "instance?" #'instance-of)
  (funcall bind "dissoc" (lambda (map &rest keys) (reduce #'without-key keys :initial-value map))))
