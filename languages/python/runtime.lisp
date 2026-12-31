;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Exceptions

(defvar *handling* nil "The exception an except clause is handling, for bare raise and __context__.")

(defun exception-class-p (x)
  (and (py-type-p x) (subtype-p x (builtin-type "BaseException"))))

(defun as-exception (x)
  (cond ((py-exception-p x) x)
        ((exception-class-p x)
         (let ((e (instantiate x nil nil)))
           (unless (py-exception-p e)
             (type-fail "calling ~A should have returned an instance of BaseException" (py-repr x)))
           e))
        (t (type-fail "exceptions must derive from BaseException"))))

(defun raise-statement (exception cause)
  (let ((e (as-exception exception)))
    (unless (eq cause +unbound+)
      (setf (py-exception-cause e) (if (null cause) nil (as-exception cause))
            (py-exception-suppress-context e) t))
    (when (and *handling* (not (eq *handling* e)) (null (py-exception-context e)))
      (setf (py-exception-context e) *handling*))
    ;; A new raise reports the new location.
    (setf (py-exception-location e) nil)
    (raise e)))

(defun reraise ()
  (unless *handling* (py-error "RuntimeError" "No active exception to reraise"))
  (signal-exception *handling*))

(defun assertion-failed (message)
  (raise (if (eq message +unbound+) (make-exception "AssertionError")
             (let ((e (make-exception "AssertionError"))) (setf (py-exception-args e) (vector message)) e))))

(defun exception-matches (exception type)
  (flet ((check (class)
           (unless (exception-class-p class)
             (type-fail "catching classes that do not inherit from BaseException is not allowed"))
           (instancep exception class)))
    (bool (if (simple-vector-p type) (some #'check type) (check type)))))

(defun run-region (code)
  (with-python-errors (funcall code)))

(defun run-try (body handler orelse final)
  ;; Runs try/except/else/finally. Returns the marker of whichever part
  ;; decided the outcome. A marker from finally overrides everything.
  (let ((pending nil) (outcome +normal+) (handled nil))
    (python-handler-case
        (progn
          (setf outcome
                (python-handler-case (run-region body)
                  (py-raised (c)
                    (if handler
                        (let* ((e (delivered (raised-exception c)))
                               (answer (let ((*handling* e)) (run-region (lambda () (funcall handler e))))))
                          (if (eq answer +unhandled+) (resignal (if (eq e (raised-exception c)) c (make-condition 'py-raised :exception e)))
                              (progn (setf handled t) answer)))
                        (progn (delivered (raised-exception c)) (resignal c))))))
          ;; else runs only when the body finished without an exception.
          (when (and orelse (not handled) (eq outcome +normal+))
            (setf outcome (run-region orelse))))
      (py-raised (c) (delivered (raised-exception c)) (setf pending c)))
    (when final
      (let ((answer (let ((*handling* (and pending (raised-exception pending)))) (run-region final))))
        (unless (eq answer +normal+)
          (return-from run-try answer))))
    (when pending (resignal pending))
    outcome))

;;; A context manager in use is a vector of its __enter__ and __exit__
;;; methods and the manager itself.

(defun context-open (manager)
  (let* ((type (py-type-of manager))
         (enter (type-lookup type "__enter__"))
         (exit (type-lookup type "__exit__")))
    (when (or (eq enter +unbound+) (eq exit +unbound+))
      (type-fail "'~A' object does not support the context manager protocol" (type-name manager)))
    (vector enter exit manager)))

(defun context-enter (context) (call-method (svref context 0) (svref context 2)))

(defun context-close (context) (call-method (svref context 1) (svref context 2) nil nil nil) nil)

(defun context-fail (context e)
  "Pass E to __exit__. True when the manager suppresses it."
  (let ((*handling* e))
    (and (truthy (run-region (lambda () (call-method (svref context 1) (svref context 2) (py-type-of e) e nil))))
         t)))

(defun run-with (manager body)
  (let* ((context (context-open manager))
         (value (context-enter context))
         (outcome +normal+))
    (python-handler-case (setf outcome (run-region (lambda () (funcall body value))))
      (py-raised (c)
        (unless (context-fail context (delivered (raised-exception c))) (resignal c))
        (return-from run-with +normal+)))
    (context-close context)
    outcome))

;;; Classes

(defun class-arguments (spec values)
  "The bases, metaclass keyword and other keywords of a class statement."
  (let ((bases nil) (metaclass nil) (keywords nil))
    (loop for kind in spec for value in values do
      (cond ((eq kind :positional) (push value bases))
            ((eq kind :star) (dolist (b (iterate-list value)) (push b bases)))
            ((equal kind "metaclass") (setf metaclass value))
            ((stringp kind) (push (cons kind value) keywords))
            (t (type-fail "unsupported class argument"))))
    (setf bases (nreverse bases))
    ;; A base that is not a class says which classes stand for it
    ;; (PEP 560): Generic[T] gives Generic.
    (let ((original nil))
      (when (notevery #'py-type-p bases)
        (let ((tuple (coerce bases 'simple-vector)) (resolved nil))
          (dolist (b bases)
            (let ((hook (if (py-type-p b) +unbound+ (lookup-attribute b "__mro_entries__"))))
              (if (eq hook +unbound+)
                  (push b resolved)
                  (let ((entries (py-call hook tuple)))
                    (unless (simple-vector-p entries) (type-fail "__mro_entries__ must return a tuple"))
                    (setf original tuple)
                    (loop for e across entries do (push e resolved))))))
          (setf bases (nreverse resolved))))
      (values bases metaclass (nreverse keywords) original))))

(defun effective-metaclass (bases metaclass)
  "The class of a new class: the most derived of the given metaclass and
the bases' classes. NIL means TYPE."
  (let ((winner (and metaclass (not (eq metaclass (builtin-type "type"))) metaclass)))
    (when (and winner (not (py-type-p winner))) (return-from effective-metaclass winner))
    (dolist (b bases winner)
      (let ((m (and (py-type-p b) (py-type-metaclass b))))
        (when m
          (cond ((or (null winner) (subtype-p m winner)) (setf winner m))
                ((subtype-p winner m))
                (t (type-fail "metaclass conflict: the metaclass of a derived class must be a (non-strict) subclass of the metaclasses of all its bases"))))))))

(defun prepare-namespace (qualname module name spec &rest values)
  "The namespace a class body runs in: a table, or the mapping the
metaclass's __prepare__ returns."
  (multiple-value-bind (bases metaclass keywords) (class-arguments spec values)
    (let* ((meta (effective-metaclass bases metaclass))
           (prepare (and meta (lookup-attribute meta "__prepare__"))))
      (if (or (null prepare) (eq prepare +unbound+))
          (make-namespace qualname module)
          (let ((ns (call-general prepare (list name (coerce bases 'simple-vector)) keywords)))
            (if (py-dict-p ns)
                ;; A plain dict needs no special handling.
                (let ((table (make-namespace qualname module)))
                  (dict-each ns (lambda (k v) (class-store table k v)))
                  table)
                (progn (set-item ns "__module__" module)
                       (set-item ns "__qualname__" qualname)
                       ns)))))))

(defun namespace-table (namespace)
  "The names a class body defined, as a table."
  (if (hash-table-p namespace) namespace
      (let ((table (make-hash-table :test 'equal)) (source (native-value namespace)))
        (if (py-dict-p source)
            (dict-each source (lambda (k v) (when (stringp k) (class-store table k v))))
            (iterate (call-attribute namespace "keys")
                     (lambda (k) (when (stringp k) (class-store table k (get-item namespace k))))))
        table)))

(defun build-class (name namespace cell spec &rest values)
  (multiple-value-bind (bases metaclass keywords original) (class-arguments spec values)
    (when original (class-store namespace "__orig_bases__" original))
    (dolist (b bases)
      (unless (py-type-p b) (type-fail "bases must be types"))
      (when (eq (py-type-native b) :final)
        (type-fail "type '~A' is not an acceptable base type" (py-type-name b))))
    (let* ((meta (effective-metaclass bases metaclass))
           (class (if meta
                      ;; The metaclass makes the class. type.__new__ runs
                      ;; __init_subclass__ and __set_name__.
                      (call-general meta
                                    (list name (coerce bases 'simple-vector)
                                          (if (hash-table-p namespace) (dict-from-table namespace) namespace))
                                    keywords)
                      (let ((class (create-class name bases namespace)))
                        (initialize-subclass class keywords)
                        class))))
      (setf (car cell) class)
      class)))

(defun create-class (name bases namespace &optional metaclass)
  (let* ((bases (or bases (list (builtin-type "object"))))
         (class (make-type name bases :module (or (gethash "__module__" namespace) "__main__"))))
    (setf (py-type-metaclass class) (effective-metaclass bases metaclass))
    (when (some (lambda (b) (eq (py-type-native b) :builtin-only)) bases)
      (type-fail "subclassing ~A is not supported yet"
                  (py-type-name (find :builtin-only bases :key #'py-type-native))))
    (dolist (k (ordered-names namespace))
      (let ((v (gethash k namespace))
            ;; The qualified name is the class's, not an attribute in its dict.
            (k (if (string= k "__qualname__") ".qualname" k)))
        ;; __new__ and __init_subclass__ are implicitly static/class methods.
        (note-order (py-type-dict class) k)
        (setf (gethash k (py-type-dict class))
              (cond ((and (equal k "__new__") (py-function-p v)) (py-staticmethod v))
                    ((and (member k '("__init_subclass__" "__class_getitem__") :test #'equal)
                          (py-function-p v))
                     (py-classmethod v))
                    (t v)))))
    ;; A class that defines __eq__ without __hash__ becomes unhashable.
    (when (and (nth-value 1 (gethash "__eq__" namespace))
               (not (nth-value 1 (gethash "__hash__" namespace))))
      (setf (gethash "__hash__" (py-type-dict class)) nil))
    (dolist (k (ordered-names namespace))
      (let* ((v (gethash k namespace))
             (hook (and (py-object-p v) (special-method v "__set_name__"))))
        (when hook (call-method hook v class k))))
    class))

(defun initialize-subclass (class keywords)
  ;; super().__init_subclass__ along the parent's MRO. object's version
  ;; accepts no keywords.
  (loop for c in (cdr (py-type-mro class))
        for hook = (gethash "__init_subclass__" (py-type-dict c) +unbound+)
        unless (eq hook +unbound+)
          do (call-general (if (py-classmethod-p hook) (py-classmethod-function hook) hook)
                           (list class) keywords)
             (return)
        finally (when keywords
                  (type-fail "~A.__init_subclass__() takes no keyword arguments" (py-type-name class)))))

;;; Modules

(defvar *modules* (make-hash-table :test 'equal))
(defvar *search-path* nil)

;; File name endings of extension modules for CPython 3.14 on Linux x86-64.
(defparameter +extension-suffixes+
  '(".cpython-314-x86_64-linux-gnu.so" ".abi3.so" ".so"))
(defvar *native-modules* (make-hash-table :test 'equal) "name -> function building the module")
;; Python sources kept in the image, see stdlib.lisp.
(defvar *embedded-sources* (make-hash-table :test 'equal))

(defun module-globals-table (module) (py-module-globals module))

(defun make-module (name &optional (globals (make-hash-table :test 'equal)))
  (let ((m (%make-py-module name globals)))
    (setf (gethash "__name__" globals) (cons name "__name__"))
    m))

(defun module-set (module name value)
  (let ((cell (gethash name (py-module-globals module))))
    (if cell (setf (car cell) value)
        (setf (gethash name (py-module-globals module)) (cons value name)))
    value))

(defun import-module (dotted)
  ;; Import each enclosing package first and record the submodule as an
  ;; attribute of its parent, as CPython does.
  (let ((dot (position #\. dotted :from-end t)))
    (if dot
        (or (gethash dotted *modules*)
            (let* ((parent (import-module (subseq dotted 0 dot)))
                   (child (import-single dotted)))
              (module-set parent (subseq dotted (1+ dot)) child)
              child))
        (import-single dotted))))

(defun import-single (dotted)
  ;; EGPY_TRACE_IMPORT=1 lists each module as it is first imported.
  (when (and (not (gethash dotted *modules*)) (egcl-ext:getenv "EGPY_TRACE_IMPORT"))
    (format *error-output* "import ~A~%" dotted))
  (or (gethash dotted *modules*)
      (let ((builder (gethash dotted *native-modules*)))
        (if builder
            (setf (gethash dotted *modules*) (funcall builder))
            (multiple-value-bind (file extension) (find-module dotted)
              (cond ((gethash dotted *embedded-sources*)
                     (load-embedded-module dotted (gethash dotted *embedded-sources*)))
                    ((null file) (py-error "ModuleNotFoundError" "No module named '~A'" dotted))
                    ;; A compiled extension module, through the C API adapter.
                    (extension (load-extension-module dotted file))
                    (t (load-module-file dotted file))))))))

(defun find-module (dotted)
  "The file to import DOTTED from, and true when it is an extension
module. In each directory a package comes first, then an extension
module, then a source file, as in CPython."
  (let ((relative (substitute #\/ #\. dotted)))
    (dolist (dir *search-path*)
      (let ((package (format nil "~A~A/__init__.py" dir relative)))
        (when (probe-file package) (return-from find-module (values package nil))))
      (dolist (suffix +extension-suffixes+)
        (let ((candidate (format nil "~A~A~A" dir relative suffix)))
          (when (probe-file candidate) (return-from find-module (values candidate t)))))
      (let ((source (format nil "~A~A.py" dir relative)))
        (when (probe-file source) (return-from find-module (values source nil)))))))

(defun find-module-file (dotted &optional module-only)
  (let ((relative (substitute #\/ #\. dotted)))
    (dolist (dir *search-path*)
      (dolist (candidate (cons (format nil "~A~A.py" dir relative)
                               (unless module-only (list (format nil "~A~A/__init__.py" dir relative)))))
        (when (probe-file candidate) (return-from find-module-file candidate))))))

(defun import-submodule (module dotted)
  (declare (ignore module))
  (import-module dotted))

(defun import-from (module name)
  ;; from package import submodule loads the submodule on demand.
  (let ((value (lookup-attribute module name)))
    (when (eq value +unbound+)
      (let ((dotted (format nil "~A.~A" (py-module-name module) name)))
        (when (or (gethash dotted *modules*) (gethash dotted *native-modules*)
                  (gethash dotted *embedded-sources*) (find-module dotted))
          (setf value (import-module dotted)))))
    (if (eq value +unbound+)
        (py-error "ImportError" "cannot import name '~A' from '~A'" name (py-module-name module))
        value)))

(defun import-all (module globals)
  ;; The names __all__ lists, else every name without a leading underscore.
  (let ((all (lookup-attribute module "__all__")))
    (if (eq all +unbound+)
        (maphash (lambda (k cell)
                   (unless (or (eql 0 (position #\_ k)) (eq (car cell) +unbound+))
                     (let ((target (global-cell k globals))) (setf (car target) (car cell)))))
                 (py-module-globals module))
        (dolist (k (iterate-list all))
          (setf (car (global-cell k globals)) (import-from module k)))))
  nil)
