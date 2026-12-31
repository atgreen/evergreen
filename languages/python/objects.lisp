;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Python values on Evergreen.
;;;
;;;   None            NIL                 int     Lisp integer
;;;   True, False     :TRUE, :FALSE       float   double-float
;;;   str             Lisp string         tuple   simple-vector
;;;   bytes           (unsigned-byte 8) vector
;;;   list, dict, set structures below    class instances  PY-OBJECT
;;;
;;; Compiled code calls these helpers through :INVOKE, or inlines the
;;; common cases (small integer arithmetic, None and bool tests).

(defvar +unbound+ (make-symbol "UNBOUND"))
(defvar +stop+ (make-symbol "STOP"))

(defvar *ids* (make-hash-table :test 'eq :weakness :key :synchronized t))
(defvar *next-id* 4096)
(defun nan-p (x)
  ;; Compare bits: an ordered comparison with a NaN traps.
  (and (typep x 'double-float)
       (let ((high (egcl-prim:double-high x)))
         (and (= (ldb (byte 11 20) high) #x7ff)
              (or (plusp (ldb (byte 20 0) high)) (plusp (egcl-prim:double-low x)))))))

(defun object-id (x)
  (or (gethash x *ids*) (setf (gethash x *ids*) (incf *next-id* 16))))

;; FOREIGN is the address of the C type this type mirrors, see capi.lisp.
;; METACLASS is the class of this class when that is not TYPE itself.
(defstruct (py-type (:constructor %make-py-type)) name (module "builtins") bases mro
  (dict (make-hash-table :test 'equal)) native foreign metaclass
  subclasses)                           ; weak references to the direct subclasses
;; VALUE is the builtin value an instance of a class derived from int,
;; str, dict and the like stands for. See NATIVE-VALUE.
(defstruct (py-object (:constructor %make-py-object (type))) type (dict nil) (value nil))
(defstruct (py-exception (:include py-object) (:constructor %make-py-exception (type)))
  (args #()) location cause context (suppress-context nil) traceback
  ;; The state machine running where it was raised, and the RuntimeError
  ;; that replaces it once it has escaped that generator (PEP 479).
  (origin :unknown) (escaped nil))

(defstruct py-function name qualname code (positional 0) names defaults kwonly kwdefaults
  star dstar dict module doc generator simple closure-p
  flavor)                         ; :COROUTINE or :ASYNC-GENERATOR for async def
;; VALUE-TYPE marks a method of a builtin value type. It takes the
;; builtin value, also when it is called on an instance of a subclass.
(defstruct (native-method (:constructor native-method (name fn))) name fn value-type)
(defstruct (bound-method (:constructor bound-method (self function))) self function)
(defstruct (py-property (:constructor py-property (fget &optional fset fdel doc))) fget fset fdel doc)
(defstruct (py-staticmethod (:constructor py-staticmethod (function))) function)
(defstruct (py-classmethod (:constructor py-classmethod (function))) function)
(defstruct (py-list (:constructor %py-list (items))) items)
(defstruct (py-dict (:constructor %make-py-dict))
  (index (make-array 8 :initial-element nil)) (hashes (make-array 8 :adjustable t :fill-pointer 0))
  (keys (make-array 8 :adjustable t :fill-pointer 0))
  (values (make-array 8 :adjustable t :fill-pointer 0)) (count 0))
(defstruct (py-set (:constructor %make-py-set (dict frozen))) dict frozen)
(defstruct (py-range (:constructor py-range (start stop step))) start stop step)
(defstruct (py-slice (:constructor py-slice (start stop step))) start stop step)
;; A generator is an iterator whose GENERATOR slot holds its state. One
;; exact structure test then serves every kind of iterator in PY-NEXT.
(defstruct (py-iterator (:constructor py-iterator (next &optional (kind "iterator") generator)))
  next kind generator)
(defstruct (py-generator (:constructor %make-py-generator))
  name code arguments thread
  next                            ; for a generator on a thread: resume it
  flavor                          ; NIL, :COROUTINE or :ASYNC-GENERATOR
  step                            ; native resume function of a state machine
  plain                           ; STEP again, unless it needs GUARDED-STEP
  cell                            ; its state: 0 new, K suspended at K, -1 finished
  control                         ; its cells, see MAKE-FAST-GENERATOR
  outer                           ; *RUNNING* when it was last resumed
  (state :created)                ; :created :suspended :running :done
  (resume nil)                    ; semaphores, for a generator on a thread
  (reply nil)
  mailbox)                        ; (kind . value) in either direction
;; FOREIGN is the address of the C module object of an extension module.
(defstruct (py-module (:constructor %make-py-module (name globals))) name globals foreign)
;; A live mapping over a table of names: module globals, whose values are
;; cells that compiled code holds (CELLS true), or the attributes of an
;; instance or a class. It is what globals() and __dict__ return.
(defstruct (py-namespace (:constructor namespace-proxy (table cells &optional read-only)))
  table cells read-only)
(defstruct (py-super (:constructor py-super (type self))) type self)
(defstruct (dict-view (:constructor dict-view (dict kind))) dict kind)
(defstruct (py-file (:constructor py-file (stream name mode))) stream name mode (closed nil))

;;; Exceptions travel through Lisp as a condition holding the Python object.

(define-condition py-raised (error)
  ((exception :initarg :exception :reader raised-exception))
  (:report (lambda (c out) (write-string (exception-text (raised-exception c)) out))))

(defvar *builtin-types* (make-hash-table :test 'equal))
(defun builtin-type (name) (or (gethash name *builtin-types*) (error "no builtin type ~A" name)))

;; The current source position. Each statement stores its location here,
;; so an error raised by any helper knows where it happened.
(defvar *location* (list "<unknown>"))

(defun current-location () (car *location*))

(defun make-exception (type-name &optional (format "") &rest args)
  (let ((e (%make-py-exception (if (py-type-p type-name) type-name (builtin-type type-name)))))
    (setf (py-exception-args e)
          (if (and (stringp format) (plusp (length format)))
              (vector (apply #'format nil format args))
              #()))
    e))

(defvar *running* nil
  "The innermost state machine generator running on this thread. Each one
links to the one that resumed it, see RUN-STEP.")

(defvar *guard* nil
  "The catch tag of the innermost state machine that handles exceptions
in its own code, when nothing nearer does. See GUARDED-STEP.")

(defun resignal (condition)
  ;; Raised again from here, as far as the generators it leaves go. Every
  ;; Python exception is raised through this function.
  (when (typep condition 'py-raised)
    (let ((e (raised-exception condition)))
      (when (py-exception-p e) (setf (py-exception-origin e) *running*))))
  (if *guard* (throw *guard* condition) (error condition)))

(defmacro python-handler-case (form &rest clauses)
  "HANDLER-CASE for code that can raise Python exceptions. Its handlers
come before an enclosing generator's, so exceptions in FORM are
signalled, not thrown to that generator."
  `(handler-case (let ((*guard* nil)) ,form) ,@clauses))

(defun signal-exception (exception)
  (resignal (make-condition 'py-raised :exception exception)))

(defun raise (exception)
  (unless (py-exception-location exception)
    (setf (py-exception-location exception) (current-location)))
  (signal-exception exception))

(defun stop-iteration-p (e)
  "True for a StopIteration that ends an iteration, not one PEP 479 replaced.
Call it where the exception is caught, after unwinding."
  (and (py-exception-p e) (eq (delivered e) e)
       (instancep e (builtin-type "StopIteration"))))

(defun delivered (e)
  "The exception Python code receives for E. Call it where E is caught,
after unwinding, and at every such place: it finishes the state machine
generators E has left, which nothing else records. A StopIteration that
left one becomes a RuntimeError (PEP 479)."
  (if (not (py-exception-p e)) e
      (let ((origin (py-exception-origin e)))
        (unless (or (eq origin :unknown) (eq origin *running*))
          (loop for g = origin then (py-generator-outer g)
                while (and g (not (eq g *running*)))
                do (setf (car (py-generator-cell g)) -1))
          (when (and origin (null (py-exception-escaped e))
                     (instancep e (builtin-type "StopIteration")))
            (let ((r (make-exception "RuntimeError" "generator raised StopIteration")))
              (setf (py-exception-cause r) e (py-exception-suppress-context r) t
                    (py-exception-location r) (py-exception-location e)
                    (py-exception-escaped e) r))))
        ;; Settled. RESIGNAL starts again from the catcher.
        (setf (py-exception-origin e) :unknown)
        (or (py-exception-escaped e) e))))

(defun finish-running ()
  "Finish every state machine on the stack, for an error nothing will catch."
  (loop for g = *running* then (py-generator-outer g) while g
        do (setf (car (py-generator-cell g)) -1)))

(defun py-error (type-name format &rest args)
  (raise (apply #'make-exception type-name format args)))

(defun type-fail (format &rest args) (apply #'py-error "TypeError" format args))

(defvar *request* nil "the request from C being answered, see capi.lisp")

(defun show-lisp-backtrace (c)
  "With EGPY_LISP_BACKTRACE set, print where a Lisp error in the runtime
came from. Such an error is a bug in egpy, not in the program."
  (when (egcl-ext:getenv "EGPY_LISP_BACKTRACE")
    (when *request*
      (format *error-output* "~&egpy: answering C: operation ~D, code ~D, on~{ ~A~}~%"
              (first *request*) (second *request*)
              (mapcar (lambda (x) (or (ignore-errors (py-repr x)) "?")) (cddr *request*))))
    (format *error-output* "~&egpy: ~A~%~{  ~A~%~}" (lisp-message c)
            (mapcar (lambda (frame)
                      (or (ignore-errors
                           (let ((*print-level* 2) (*print-length* 4) (*print-circle* t))
                             (let ((text (with-output-to-string (out) (egcl-ext:print-frame frame out))))
                               (subseq text 0 (min 160 (length text))))))
                          "?"))
                    (ignore-errors (egcl-ext:compute-backtrace 0 40))))))

;; Lisp conditions from helpers become Python exceptions at the first
;; boundary that can handle them.
(defun translate-condition (c)
  (if (typep c 'py-raised) c
      (let ((e (typecase c
                 (division-by-zero (make-exception "ZeroDivisionError" "division by zero"))
                 (floating-point-overflow (make-exception "OverflowError" "numerical result out of range"))
                 (floating-point-invalid-operation (make-exception "ValueError" "math domain error"))
                 (storage-condition (make-exception "MemoryError"))
                 ((or type-error program-error)
                  (show-lisp-backtrace c)
                  (make-exception "TypeError" "~A" (lisp-message c)))
                 (incomplete-source (make-exception "SyntaxError" "incomplete input"))
                 (python-syntax-error (make-exception "SyntaxError" "~A" (syntax-error-message c)))
                 (t (make-exception "RuntimeError" "~A" (lisp-message c))))))
        (setf (py-exception-location e) (current-location)
              (py-exception-origin e) *running*)
        (make-condition 'py-raised :exception e))))

(defun lisp-message (c)
  ;; An internal type error names what it got: it is a bug in the runtime.
  (handler-case
      (if (typep c 'type-error)
          (format nil "internal error: ~A is not ~A"
                  (let ((datum (type-error-datum c)))
                    (if (or (py-object-p datum) (stringp datum) (numberp datum) (symbolp datum))
                        (format nil "~A (~A)" (py-repr datum) (type-name datum))
                        (type-of datum)))
                  (type-error-expected-type c))
          (princ-to-string c))
    (error () (string (type-of c)))))

(defmacro with-python-errors (&body body)
  ;; Translate before unwinding so the location is the failing one.
  `(handler-bind ((error (lambda (c) (unless (typep c 'py-raised) (resignal (translate-condition c))))))
     ,@body))

;;; Types

(defun compute-mro (type bases)
  ;; C3 linearization, as CPython does.
  (let ((sequences (append (mapcar (lambda (b) (copy-list (py-type-mro b))) bases)
                           (list (copy-list bases))))
        (result (list type)))
    (loop
      (setf sequences (remove nil sequences))
      (unless sequences (return (nreverse result)))
      (let ((candidate
              (loop for seq in sequences for head = (car seq)
                    unless (some (lambda (s) (member head (cdr s))) sequences)
                      return head)))
        (unless candidate
          (type-fail "Cannot create a consistent method resolution order (MRO) for bases ~{~A~^, ~}"
                      (mapcar #'py-type-name bases)))
        (push candidate result)
        (setf sequences (mapcar (lambda (s) (if (eq (car s) candidate) (cdr s) s)) sequences))))))

(defun make-type (name bases &key (module "builtins") native)
  (let ((type (%make-py-type :name name :module module :bases bases :native native)))
    (setf (py-type-mro type) (compute-mro type bases))
    ;; Classes made by a program are listed by __subclasses__.
    (unless native
      (dolist (base bases)
        (push (egcl-prim:weak-reference (cons nil nil) type) (py-type-subclasses base))))
    type))

(defun direct-subclasses (type)
  "The live direct subclasses of TYPE, oldest first."
  ;; The primitive is compiled in line: it has no function to pass.
  (let ((live nil) (classes nil))
    (dolist (token (reverse (py-type-subclasses type)))
      (let ((class (egcl-prim:weak-reference token)))
        (when class (push token live) (setf classes (nconc classes (list class))))))
    (setf (py-type-subclasses type) live)
    classes))

(defun type-lookup (type name)
  ;; Search the method resolution order. Class dictionaries are live,
  ;; so a method assigned after compilation is seen on the next lookup.
  (dolist (class (py-type-mro type) +unbound+)
    (multiple-value-bind (value found) (gethash name (py-type-dict class))
      (when found (return value)))))

(defun subtype-p (type parent) (and (member parent (py-type-mro type)) t))

(defun type-variable (name) (intern (format nil "*TYPE-~:@(~A~)*" name) :evergreen.python))

(defmacro bt (name)
  ;; Each builtin type lives in its own special variable for fast access.
  (let ((sym (type-variable name)))
    `(locally (declare (special ,sym)) ,sym)))

;;; In EGCL a structure test that fails, or that matches a subtype, calls
;;; a helper and costs about 23 ns. One that matches exactly, or a test
;;; for a builtin Lisp type, costs 1 to 3 ns. Hot dispatch therefore
;;; tests builtin types first and structure types in order of use.

(defun py-type-of (x)
    (typecase x
      (null (bt "NoneType"))
      (string (bt "str"))
      (integer (bt "int"))
      (double-float (bt "float"))
      (complex (bt "complex"))
      (simple-vector (bt "tuple"))
      ((vector (unsigned-byte 8)) (bt "bytes"))
      (py-list (bt "list"))
      (py-dict (bt "dict"))
      (py-object (py-object-type x))
      (symbol (case x
                ((:true :false) (bt "bool"))
                (:not-implemented (bt "NotImplementedType"))
                (:ellipsis (bt "ellipsis"))
                (t (bt "object"))))
      (py-type (or (py-type-metaclass x) (bt "type")))
      (py-set (if (py-set-frozen x) (bt "frozenset") (bt "set")))
      (py-function (bt "function"))
      (bound-method (bt "method"))
      (native-method (bt "builtin_function_or_method"))
      (function (bt "builtin_function_or_method"))
      (py-range (bt "range"))
      (py-slice (bt "slice"))
      (py-iterator (let ((g (py-iterator-generator x)))
                     (cond ((null g) (bt "iterator"))
                           ((null (py-generator-flavor g)) (bt "generator"))
                           ((eq (py-generator-flavor g) :coroutine) (bt "coroutine"))
                           (t (bt "async_generator")))))
      (py-module (bt "module"))
      (py-namespace (if (py-namespace-read-only x) (bt "mappingproxy") (bt "namespace")))
      (py-property (bt "property"))
      (py-staticmethod (bt "staticmethod"))
      (py-classmethod (bt "classmethod"))
      (py-super (bt "super"))
      (dict-view (case (dict-view-kind x) (:keys (bt "dict_keys")) (:values (bt "dict_values")) (t (bt "dict_items"))))
      (py-file (bt "TextIOWrapper"))
      (t (bt "object"))))

(defun instancep (x type) (subtype-p (py-type-of x) type))

(defun bool (generalized) (if generalized :true :false))

(defun special-method (x name)
  "Look up a special method on X's type, as Python does, ignoring the instance."
  (let ((method (type-lookup (py-type-of x) name)))
    (if (eq method +unbound+) nil method)))

(defun call-special (x name &rest args)
  (let ((method (special-method x name)))
    (if method (values (apply #'call-method method x args) t) (values nil nil))))

(defun native-value (x)
  "The builtin value X stands for: X itself, or the value an instance of
a class derived from a builtin type carries."
  (if (py-object-p x) (or (py-object-value x) x) x))

(defun call-method (method self &rest args)
  ;; METHOD came from a class dictionary. Bind it the way attribute
  ;; lookup would, without allocating a bound method object.
  (typecase method
    (py-function (apply #'call-function method self args))
    (native-method (apply (native-method-fn method)
                          (if (native-method-value-type method) (native-value self) self)
                          args))
    (py-staticmethod (apply #'py-call (py-staticmethod-function method) args))
    (py-classmethod (apply #'py-call (py-classmethod-function method) (py-type-of self) args))
    (function (apply method self args))
    (t (apply #'py-call (bind-descriptor method self (py-type-of self)) args))))

;;; Attributes

(defun type-name (x) (py-type-name (py-type-of x)))

(defun qualified-name (type)
  (if (equal (py-type-module type) "builtins") (py-type-name type)
      (format nil "~A.~A" (py-type-module type) (py-type-name type))))

(defun bind-descriptor (attr self owner)
  (typecase attr
    ((or py-function native-method) (if self (bound-method self attr) attr))
    (py-classmethod (bound-method owner (py-classmethod-function attr)))
    (py-staticmethod (py-staticmethod-function attr))
    (py-property (if self (py-call (or (py-property-fget attr) (py-error "AttributeError" "property has no getter")) self)
                     attr))
    (py-object
     (let ((get (special-method attr "__get__")))
       (if get (call-method get attr self owner) attr)))
    (t attr)))

(defun data-descriptor-p (attr)
  (or (py-property-p attr)
      (and (py-object-p attr) (special-method attr "__set__") t)))

(defvar *method-epoch* 0
  "Changes whenever a class dictionary may have. Call sites cache the
method they found for a type until it does, see SITE-METHOD.")

(defun instance-dict (x &optional create)
  (typecase x
    (py-object (or (py-object-dict x)
                   (and create (setf (py-object-dict x) (make-hash-table :test 'equal)))))
    (py-function (or (py-function-dict x)
                     (and create (setf (py-function-dict x) (make-hash-table :test 'equal)))))
    ;; Assigning and deleting class attributes come through here.
    (py-type (incf *method-epoch*) (py-type-dict x))))

(defun py-getattr (x name &optional (default +unbound+))
  (let ((value (lookup-attribute x name)))
    (cond ((not (eq value +unbound+)) value)
          ((not (eq default +unbound+)) default)
          (t (let ((hook (and (not (py-type-p x)) (special-method x "__getattr__"))))
               (if hook (call-method hook x name)
                   (attribute-error x name)))))))

(defun attribute-error (x name)
  (cond ((py-type-p x)
         (py-error "AttributeError" "type object '~A' has no attribute '~A'" (py-type-name x) name))
        ((py-module-p x)
         (py-error "AttributeError" "module '~A' has no attribute '~A'" (py-module-name x) name))
        (t (py-error "AttributeError" "'~A' object has no attribute '~A'" (type-name x) name))))

(defun lookup-attribute (x name)
  (cond
    ((py-type-p x)
     (cond ((equal name "__name__") (py-type-name x))
           ((equal name "__qualname__") (or (gethash ".qualname" (py-type-dict x)) (py-type-name x)))
           ((equal name "__module__") (py-type-module x))
           ((equal name "__mro__") (coerce (py-type-mro x) 'simple-vector))
           ((equal name "__bases__") (coerce (py-type-bases x) 'simple-vector))
           ((equal name "__dict__") (namespace-proxy (py-type-dict x) nil t))
           ;; A class has its own annotations, never those of a base.
           ((equal name "__annotations__") (class-annotations x))
           ((equal name "__annotate__") (values (gethash "__annotate__" (py-type-dict x))))
           (t (let* ((metatype (or (py-type-metaclass x) (builtin-type "type")))
                     (meta (if (py-type-metaclass x) (type-lookup metatype name) +unbound+))
                     ;; A data descriptor of the metaclass, such as a
                     ;; property, comes before the class's own attributes.
                     (attr (if (and (not (eq meta +unbound+)) (data-descriptor-p meta))
                               +unbound+
                               (type-lookup x name))))
                (if (eq attr +unbound+)
                    (let ((meta (if (eq meta +unbound+) (type-lookup metatype name) meta)))
                      (cond ((not (eq meta +unbound+)) (bind-descriptor meta x metatype))
                            ;; A type made in C answers for its own attributes.
                            ((py-type-foreign x)
                             (let ((value (foreign-type-attribute x name)))
                               (if (eq value +unbound+) (type-intrinsic x name) value)))
                            (t (type-intrinsic x name))))
                    (typecase attr
                      (py-classmethod (bound-method x (py-classmethod-function attr)))
                      (py-staticmethod (py-staticmethod-function attr))
                      (py-object (let ((get (special-method attr "__get__")))
                                   (if get (call-method get attr nil x) attr)))
                      (t attr)))))))
    ((py-module-p x)
     (cond ((equal name "__name__") (py-module-name x))
           ((equal name "__dict__") (namespace-proxy (py-module-globals x) t))
           (t (let ((cell (gethash name (py-module-globals x))))
                (if (and cell (not (eq (car cell) +unbound+))) (car cell) +unbound+)))))
    ((py-super-p x) (super-lookup x name))
    (t
     (let* ((type (py-type-of x))
            (attr (type-lookup type name)))
       (cond ((and (not (eq attr +unbound+)) (data-descriptor-p attr))
              (bind-descriptor attr x type))
             (t
              (let ((dict (instance-dict x)))
                (multiple-value-bind (value found) (if dict (gethash name dict) (values nil nil))
                  (cond (found value)
                        ((not (eq attr +unbound+)) (bind-descriptor attr x type))
                        (t (intrinsic-attribute x name)))))))))))

(defun intrinsic-attribute (x name)
  (cond ((equal name "__class__") (py-type-of x))
        ((and (py-exception-p x) (equal name "args")) (py-exception-args x))
        ((and (py-exception-p x) (equal name "__cause__")) (py-exception-cause x))
        ((and (py-exception-p x) (equal name "__context__")) (py-exception-context x))
        ((and (py-exception-p x) (equal name "__traceback__")) nil)
        ((and (py-object-p x) (equal name "__dict__"))
         (namespace-proxy (instance-dict x t) nil))
        ((py-function-p x)
         (cond ((equal name "__name__") (py-function-name x))
               ((equal name "__qualname__") (py-function-qualname x))
               ((equal name "__doc__") (py-function-doc x))
               ((equal name "__module__") (py-function-module x))
               ((equal name "__defaults__")
                (and (py-function-defaults x) (coerce (py-function-defaults x) 'simple-vector)))
               (t (function-attribute x name))))
        ((bound-method-p x)
         (cond ((equal name "__self__") (bound-method-self x))
               ((equal name "__func__") (bound-method-function x))
               ((member name '("__name__" "__qualname__" "__doc__" "__module__" "__code__"
                               "__defaults__" "__kwdefaults__" "__annotations__" "__wrapped__")
                        :test #'equal)
                (lookup-attribute (bound-method-function x) name))
               (t +unbound+)))
        ((and (native-method-p x) (member name '("__name__" "__qualname__") :test #'equal))
         (native-method-name x))
        ((and (functionp x) (member name '("__name__" "__qualname__") :test #'equal)) (builtin-name x))
        ((and (or (functionp x) (native-method-p x)) (equal name "__module__")) "builtins")
        ((and (or (functionp x) (native-method-p x)) (equal name "__self__")) nil)
        ((and (or (functionp x) (native-method-p x)) (equal name "__text_signature__")) nil)
        ((and (equal name "__doc__") (not (py-property-p x)) (not (py-function-p x))) nil)
        ((py-slice-p x)
         (cond ((equal name "start") (py-slice-start x))
               ((equal name "stop") (py-slice-stop x))
               ((equal name "step") (py-slice-step x))
               (t +unbound+)))
        ((py-range-p x)
         (cond ((equal name "start") (py-range-start x))
               ((equal name "stop") (py-range-stop x))
               ((equal name "step") (py-range-step x))
               (t +unbound+)))
        ((py-property-p x)
         (cond ((equal name "fget") (py-property-fget x))
               ((equal name "fset") (py-property-fset x))
               ((equal name "fdel") (py-property-fdel x))
               ((equal name "__doc__") (py-property-doc x))
               ((equal name "__isabstractmethod__") (abstract-p (py-property-fget x)))
               (t +unbound+)))
        ((or (py-staticmethod-p x) (py-classmethod-p x))
         (let ((f (if (py-staticmethod-p x) (py-staticmethod-function x) (py-classmethod-function x))))
           (cond ((member name '("__func__" "__wrapped__") :test #'equal) f)
                 ((equal name "__isabstractmethod__") (abstract-p f))
                 ((member name '("__name__" "__qualname__" "__doc__" "__module__") :test #'equal)
                  (lookup-attribute f name))
                 (t +unbound+))))
        ;; An instance of a subclass of a builtin type has what its value has.
        ((and (py-object-p x) (py-object-value x) (not (eq (py-object-value x) x)))
         (intrinsic-attribute (py-object-value x) name))
        (t +unbound+)))

(defun abstract-p (f)
  (let ((flag (and f (lookup-attribute f "__isabstractmethod__"))))
    (bool (and flag (not (eq flag +unbound+)) (truthy flag)))))

(defun super-lookup (s name)
  ;; super(T, x): when x is an instance of T, which includes a class
  ;; whose metaclass is T, search the class of x after T and bind to x.
  ;; Otherwise x is a subclass of T: search x's own order, as a
  ;; classmethod's super() does.
  (let* ((self (py-super-self s))
         (type (py-super-type s))
         (class-of-self (py-type-of self))
         (as-instance (member type (py-type-mro class-of-self)))
         (start (if as-instance class-of-self self))
         (mro (cdr (if as-instance as-instance (and (py-type-p self) (member type (py-type-mro self)))))))
    (dolist (class mro (py-error "AttributeError" "'super' object has no attribute '~A'" name))
      (multiple-value-bind (value found) (gethash name (py-type-dict class))
        (when found
          (return (if as-instance
                      (bind-descriptor value self start)
                      (typecase value
                        (py-classmethod (bound-method self (py-classmethod-function value)))
                        (py-staticmethod (py-staticmethod-function value))
                        (t value)))))))))

(defun py-setattr (x name value)
  (let ((hook (and (or (py-object-p x) (and (py-type-p x) (py-type-metaclass x)))
                   (special-method x "__setattr__"))))
    (if (and hook (not (eq hook (type-lookup (builtin-type "object") "__setattr__"))))
        (call-method hook x name value)
        (generic-setattr x name value)))
  nil)

(defun generic-setattr (x name value)
  (let ((attr (if (py-type-p x) +unbound+ (type-lookup (py-type-of x) name))))
    (cond
      ((py-property-p attr)
       (let ((setter (py-property-fset attr)))
         (unless setter (py-error "AttributeError" "property '~A' of '~A' object has no setter" name (type-name x)))
         (py-call setter x value)))
      ((and (py-object-p attr) (special-method attr "__set__"))
       (call-method (special-method attr "__set__") attr x value))
      ((and (py-property-p x) (equal name "__doc__")) (setf (py-property-doc x) value))
      ((py-module-p x)
       (let ((cell (gethash name (py-module-globals x))))
         (if cell (setf (car cell) value)
             (setf (gethash name (py-module-globals x)) (list value)))))
      ((py-exception-p x)
       (cond ((equal name "args") (setf (py-exception-args x) (coerce (iterate-list value) 'simple-vector)))
             ((equal name "__cause__") (setf (py-exception-cause x) value
                                             (py-exception-suppress-context x) t))
             ((equal name "__context__") (setf (py-exception-context x) value))
             ((equal name "__traceback__"))
             (t (setf (gethash name (instance-dict x t)) value))))
      ((and (py-type-p x) (eq (py-type-native x) :builtin))
       (type-fail "cannot set '~A' attribute of immutable type '~A'" name (py-type-name x)))
      ((or (py-object-p x) (py-function-p x) (py-type-p x))
       (cond ((and (py-function-p x) (equal name "__name__")) (setf (py-function-name x) value))
             ;; f.__defaults__ = (...) changes what a call fills in.
             ((and (py-function-p x) (equal name "__defaults__"))
              (setf (py-function-defaults x)
                    (and value (plusp (length (native-value value)))
                         (coerce (iterate-list value) 'simple-vector))))
             ((and (py-function-p x) (equal name "__kwdefaults__"))
              (setf (py-function-kwdefaults x)
                    (let ((pairs nil))
                      (when value (dict-each (native-value value) (lambda (k v) (push (cons k v) pairs))))
                      (nreverse pairs))))
             ((and (py-function-p x) (equal name "__module__")) (setf (py-function-module x) value))
             ((and (py-type-p x) (equal name "__name__")) (setf (py-type-name x) value))
             ((and (py-type-p x) (equal name "__module__")) (setf (py-type-module x) value))
             ((and (py-type-p x) (equal name "__qualname__"))
              (setf (gethash ".qualname" (py-type-dict x)) value))
             ;; A new __annotate__ replaces annotations computed from the old one.
             ((and (or (py-function-p x) (py-type-p x)) (equal name "__annotate__"))
              (let ((dict (instance-dict x t)))
                (remhash "__annotations__" dict)
                (remhash "__annotations_cache__" dict)
                (remhash ".annotate" dict)
                (setf (gethash name dict) value)))
             ((and (py-function-p x) (equal name "__qualname__")) (setf (py-function-qualname x) value))
             ((and (py-function-p x) (equal name "__doc__")) (setf (py-function-doc x) value))
             (t (setf (gethash name (instance-dict x t)) value))))
      (t (if (eq attr +unbound+)
             (py-error "AttributeError" "'~A' object has no attribute '~A' and no __dict__ for setting new attributes"
                       (type-name x) name)
             (py-error "AttributeError" "'~A' object attribute '~A' is read-only" (type-name x) name))))))

(defun py-delattr (x name)
  (let ((attr (if (py-type-p x) +unbound+ (type-lookup (py-type-of x) name))))
    (cond ((py-property-p attr)
           (unless (py-property-fdel attr) (py-error "AttributeError" "can't delete attribute"))
           (py-call (py-property-fdel attr) x))
          ((py-module-p x)
           (let ((cell (gethash name (py-module-globals x))))
             (if (and cell (not (eq (car cell) +unbound+))) (setf (car cell) +unbound+)
                 (attribute-error x name))))
          (t (let ((dict (instance-dict x)))
               (unless (and dict (remhash name dict)) (attribute-error x name))))))
  nil)

;;; Calls

(defvar *builtin-names* (make-hash-table :test 'eq :weakness :key :synchronized t))
(defun builtin-name (fn) (or (gethash fn *builtin-names*) "<builtin>"))

(defun keyword-symbol (name)
  (intern (string-upcase (substitute #\- #\_ name)) :keyword))

(defun call-function (f &rest args)
  (if (and (py-function-simple f) (= (length args) (py-function-positional f)))
      (apply (py-function-code f) args)
      (call-general f args nil)))

(defun py-call (f &rest args)
  (typecase f
    (function (apply f args))
    (py-function (apply #'call-function f args))
    (bound-method
     (let ((function (bound-method-function f)))
       ;; A bound method always passes what it is bound to, also when
       ;; it wraps a class, as classmethod(GenericAlias) does.
       (if (or (py-function-p function) (native-method-p function) (functionp function))
           (apply #'call-method function (bound-method-self f) args)
           (call-general function (cons (bound-method-self f) args) nil))))
    (t (call-general f args nil))))

(defun call-general (f args keywords)
  "Call F with positional ARGS and KEYWORDS, an alist of (name . value)."
  (typecase f
    (py-function (apply (py-function-code f) (bind-arguments f args keywords)))
    (bound-method (call-general (bound-method-function f) (cons (bound-method-self f) args) keywords))
    (native-method (call-general (native-method-fn f)
                                 (if (and (native-method-value-type f) args)
                                     (cons (native-value (car args)) (cdr args))
                                     args)
                                 keywords))
    (function (call-lisp-function f args keywords))
    ;; A staticmethod object calls the function it wraps.
    (py-staticmethod (call-general (py-staticmethod-function f) args keywords))
    (py-type (let ((meta (py-type-metaclass f)))
               ;; A metaclass decides what calling its classes does.
               (if meta
                   (call-general (type-lookup meta "__call__") (cons f args) keywords)
                   (instantiate f args keywords))))
    (t (if (and (py-object-p f) (py-type-foreign (py-object-type f)))
           ;; An object from a C extension: let its own call slot decide.
           (foreign-call f args keywords)
           (let ((method (special-method f "__call__")))
             (unless method (type-fail "'~A' object is not callable" (type-name f)))
             (call-general (bind-descriptor method f (py-type-of f)) args keywords))))))

(defun bind-arguments (f args keywords)
  ;; Python's rules: positional parameters fill from ARGS, extras go to
  ;; *args, keywords fill by name or go to **kwargs, then defaults.
  (let* ((names (py-function-names f))
         (npos (py-function-positional f))
         (nkw (length (py-function-kwonly f)))
         (slots (make-array (+ npos nkw) :initial-element +unbound+))
         (extra nil) (extra-keywords nil)
         (fname (py-function-qualname f)))
    (loop for arg in args for i from 0
          do (if (< i npos) (setf (aref slots i) arg) (push arg extra)))
    (when (and extra (not (py-function-star f)))
      (let ((given (+ npos (length extra))) (optional (length (py-function-defaults f))))
        (if (plusp optional)
            (type-fail "~A() takes from ~D to ~D positional arguments but ~D ~:[were~;was~] given"
                       fname (- npos optional) npos given (= given 1))
            (type-fail "~A() takes ~D positional argument~:P but ~D ~:[were~;was~] given"
                       fname npos given (= given 1)))))
    (loop for (name . value) in keywords do
      (let ((index (position name names :test #'string=)))
        (cond ((and index (< index (+ npos nkw)))
               (unless (eq (aref slots index) +unbound+)
                 (type-fail "~A() got multiple values for argument '~A'" fname name))
               (setf (aref slots index) value))
              ((py-function-dstar f) (push (cons name value) extra-keywords))
              (t (type-fail "~A() got an unexpected keyword argument '~A'" fname name)))))
    (let ((defaults (py-function-defaults f)) (missing nil))
      (loop for i from 0 below npos
            when (eq (aref slots i) +unbound+)
              do (let ((d (- i (- npos (length defaults)))))
                   (if (and defaults (>= d 0)) (setf (aref slots i) (aref defaults d))
                       (push (aref names i) missing))))
      (when missing
        (setf missing (nreverse missing))
        (type-fail "~A() missing ~D required positional argument~:P: ~A"
                    fname (length missing) (name-list-text missing)))
      (loop for i from npos below (+ npos nkw)
            when (eq (aref slots i) +unbound+)
              do (let ((default (assoc (aref names i) (py-function-kwdefaults f) :test #'string=)))
                   (if default (setf (aref slots i) (cdr default))
                       (push (aref names i) missing))))
      (when missing
        (setf missing (nreverse missing))
        (type-fail "~A() missing ~D required keyword-only argument~:P: ~A"
                    fname (length missing) (name-list-text missing))))
    (append (coerce slots 'list)
            (when (py-function-star f) (list (coerce (nreverse extra) 'simple-vector)))
            (when (py-function-dstar f)
              (let ((d (make-dict)))
                (loop for (name . value) in (nreverse extra-keywords) do (dict-set d name value))
                (list d))))))

(defun name-list-text (names)
  (let ((quoted (mapcar (lambda (n) (format nil "'~A'" n)) names)))
    (case (length quoted)
      (1 (first quoted))
      (2 (format nil "~A and ~A" (first quoted) (second quoted)))
      (t (format nil "~{~A~^, ~} and ~A" (butlast quoted) (car (last quoted)))))))

(defun instantiate (type args keywords)
  (let ((new (type-lookup type "__new__")))
    (when (eq new +unbound+) (type-fail "cannot create '~A' instances" (py-type-name type)))
    (let ((object (call-general (if (py-staticmethod-p new) (py-staticmethod-function new) new)
                                (cons type args) keywords)))
      (when (and (instancep object type) (not (eq (py-type-native type) :builtin)))
        (let ((init (type-lookup type "__init__")))
          (unless (eq init +unbound+)
            (let ((result (call-general init (cons object args) keywords)))
              (when result (type-fail "__init__() should return None, not '~A'" (type-name result)))))))
      object)))

(defun native-base (type)
  (find-if #'py-type-native (py-type-mro type)))

;;; Truth, equality and hashing

(defun truth (x)
  "Return :TRUE or :FALSE by Python's truth testing rules."
  (typecase x
    (null :false)
    (symbol (if (eq x :false) :false :true))
    (integer (if (zerop x) :false :true))
    (double-float (if (zerop x) :false :true))
    (complex (if (zerop x) :false :true))
    (string (if (zerop (length x)) :false :true))
    (py-list (if (zerop (length (py-list-items x))) :false :true))
    (vector (if (zerop (length x)) :false :true))
    (py-dict (if (zerop (py-dict-count x)) :false :true))
    (py-set (if (zerop (py-dict-count (py-set-dict x))) :false :true))
    (py-range (if (zerop (range-length x)) :false :true))
    (dict-view (if (zerop (py-dict-count (dict-view-dict x))) :false :true))
    (py-object
     (let ((method (special-method x "__bool__")))
       (if method
           (let ((answer (call-method method x)))
             (unless (member answer '(:true :false))
               (type-fail "__bool__ should return bool, returned ~A" (type-name answer)))
             answer)
           (let ((len (special-method x "__len__")))
             (if len (if (zerop (check-length (call-method len x))) :false :true) :true)))))
    (t :true)))

(defun truthy (x) (eq (truth x) :true))

(defun check-length (n)
  (cond ((not (integerp n)) (type-fail "'~A' object cannot be interpreted as an integer" (type-name n)))
        ((minusp n) (py-error "ValueError" "__len__() should return >= 0"))
        (t n)))

(defun numeric (x)
  (case x (:true 1) (:false 0) (t x)))

(defun number-p (x) (or (realp x) (eq x :true) (eq x :false)))

(defun string-equal-p (a b)
  (let ((n (length a)))
    (and (= n (length b))
         (dotimes (i n t)
           (unless (char= (char a i) (char b i)) (return nil))))))

(defun py-eq (x y)
  "Python ==, as a Lisp generalized boolean."
  (cond
    ((eq x y) (not (and (floatp x) (nan-p x))))
    ((and (stringp x) (stringp y)) (string-equal-p x y))
    ((and (number-p x) (number-p y)) (= (numeric x) (numeric y)))
    ((or (complexp x) (complexp y))
     (and (or (complexp x) (number-p x)) (or (complexp y) (number-p y)) (= (numeric x) (numeric y))))
    ((and (simple-vector-p x) (simple-vector-p y))
     (and (= (length x) (length y)) (every #'py-eq x y)))
    ((and (py-list-p x) (py-list-p y))
     (let ((a (py-list-items x)) (b (py-list-items y)))
       (and (= (length a) (length b)) (every #'py-eq a b))))
    ((and (typep x '(vector (unsigned-byte 8))) (typep y '(vector (unsigned-byte 8))))
     (equalp x y))
    ((and (py-dict-p x) (py-dict-p y)) (dict-equal x y))
    ((py-namespace-p x) (py-eq (namespace-snapshot x) y))
    ((py-namespace-p y) (py-eq x (namespace-snapshot y)))
    ((and (py-set-p x) (py-set-p y))
     (and (= (set-count x) (set-count y)) (set-subset-p x y)))
    ((and (py-range-p x) (py-range-p y))
     (and (= (range-length x) (range-length y))
          (or (zerop (range-length x))
              (and (= (py-range-start x) (py-range-start y))
                   (or (= (range-length x) 1) (= (py-range-step x) (py-range-step y)))))))
    ((and (bound-method-p x) (bound-method-p y))
     (and (eq (bound-method-self x) (bound-method-self y))
          (eq (bound-method-function x) (bound-method-function y))))
    ((or (py-object-p x) (py-object-p y))
     (let ((answer (rich-compare x y "__eq__" "__eq__")))
       (if (eq answer :not-implemented) nil (truthy answer))))
    (t nil)))

(defun py-ne (x y)
  (if (or (py-object-p x) (py-object-p y))
      (let ((answer (rich-compare x y "__ne__" "__ne__")))
        (if (eq answer :not-implemented) (not (py-eq x y)) (truthy answer)))
      (not (py-eq x y))))

(defun rich-compare (x y op reflected)
  ;; Try the right operand first when its type is a proper subclass.
  (let* ((tx (py-type-of x)) (ty (py-type-of y))
         (fx (special-method x op)) (fy (special-method y reflected)))
    (flet ((try-left () (if fx (call-method fx x y) :not-implemented))
           (try-right () (if fy (call-method fy y x) :not-implemented)))
      (if (and (not (eq tx ty)) (subtype-p ty tx) fy)
          (let ((r (try-right))) (if (eq r :not-implemented) (try-left) r))
          (let ((r (try-left))) (if (eq r :not-implemented) (try-right) r))))))

(defun hash-integer (n)
  ;; CPython's numeric hash, modulo the Mersenne prime 2**61 - 1.
  (if (and (typep n 'fixnum) (< -1 n #.(expt 2 59)))
      n
      (let* ((p #.(1- (expt 2 61))) (h (mod (abs n) p)))
        (when (minusp n) (setf h (- h)))
        (if (= h -1) -2 h))))

(defun string-hash (s)
  (let ((h 5381))
    (dotimes (i (length s) h)
      (setf h (logand (+ (* h 33) (char-code (char s i))) #.(1- (expt 2 50)))))))

(defun py-hash (x)
  (typecase x
    (null 1234567)
    (symbol (case x (:true 1) (:false 0) (t (object-id x))))
    (integer (hash-integer x))
    (double-float
     (cond ((nan-p x) (object-id x))
           ((> (abs x) most-positive-double-float) (if (plusp x) 314159 -314159))
           (t (let ((r (rational x)))
                (if (integerp r) (hash-integer r)
                    (let* ((p (1- (expt 2 61)))
                           (h (mod (* (numerator (abs r)) (mod-inverse (denominator r) p)) p)))
                      (when (minusp r) (setf h (- h)))
                      (if (= h -1) -2 h)))))))
    (complex (if (zerop (imagpart x)) (py-hash (realpart x))
                 (logand (+ (py-hash (realpart x)) (* 1000003 (py-hash (imagpart x)))) #.(1- (expt 2 60)))))
    (string (string-hash x))
    (simple-vector
     (let ((h #x345678))
       (loop for item across x do (setf h (logand (+ (* h 1000003) (py-hash item)) #xFFFFFFFFFFFF)))
       h))
    ((vector (unsigned-byte 8)) (sxhash (map 'string #'code-char x)))
    ((or py-list py-dict) (type-fail "unhashable type: '~A'" (type-name x)))
    (py-set (if (py-set-frozen x)
                (let ((h 0))
                  (dict-each (py-set-dict x) (lambda (k v) (declare (ignore v)) (setf h (logxor h (py-hash k)))))
                  h)
                (type-fail "unhashable type: 'set'")))
    (py-object
     (let ((method (special-method x "__hash__")))
       (cond ((null method)
              (type-fail "unhashable type: '~A'" (type-name x)))
             ((eq method (type-lookup (builtin-type "object") "__hash__")) (object-id x))
             (t (let ((h (call-method method x)))
                  (unless (integerp h) (type-fail "__hash__ method should return an integer"))
                  h)))))
    (t (object-id x))))

(defun mod-inverse (a m)
  (let ((g m) (x 0) (y 1) (aa a))
    (loop until (zerop aa) do
      (multiple-value-bind (q r) (floor g aa)
        (psetf g aa aa r x y y (- x (* q y)))))
    (mod x m)))

;;; Dictionaries keep insertion order in the parallel KEYS, VALUES and
;;; HASHES vectors. INDEX is an open addressing table of positions in
;;; them, a power of two long and at most half full. A deleted entry
;;; keeps its index slot and holds +STOP+ as its key.

(defun make-dict () (%make-py-dict))

(defun dict-position (d key &optional (hash (py-hash key)))
  (let* ((index (py-dict-index d)) (mask (1- (length index)))
         (keys (py-dict-keys d)) (hashes (py-dict-hashes d)))
    (loop for slot = (logand hash mask) then (logand (1+ slot) mask)
          for i = (svref index slot)
          while i
          do (when (eql (aref hashes i) hash)
               (let ((k (aref keys i)))
                 (when (or (eq k key) (py-eq k key)) (return i)))))))

(defun dict-index-entry (index hash position)
  (let ((mask (1- (length index))))
    (loop for slot = (logand hash mask) then (logand (1+ slot) mask)
          while (svref index slot)
          finally (setf (svref index slot) position))))

(defun dict-grow (d)
  (let ((index (make-array (* 4 (length (py-dict-index d))) :initial-element nil))
        (hashes (py-dict-hashes d)))
    (dotimes (i (fill-pointer hashes)) (dict-index-entry index (aref hashes i) i))
    (setf (py-dict-index d) index)))

(defun dict-get (d key &optional default)
  (let ((i (dict-position d key)))
    (if i (values (aref (py-dict-values d) i) t) (values default nil))))

(defun dict-set (d key value)
  (let* ((hash (py-hash key)) (i (dict-position d key hash)))
    (if i (setf (aref (py-dict-values d) i) value)
        (let ((position (fill-pointer (py-dict-keys d))))
          (when (>= (* 2 (1+ position)) (length (py-dict-index d))) (dict-grow d))
          (vector-push-extend key (py-dict-keys d))
          (vector-push-extend value (py-dict-values d))
          (vector-push-extend hash (py-dict-hashes d))
          (dict-index-entry (py-dict-index d) hash position)
          (incf (py-dict-count d))))
    value))

(defun dict-delete (d key)
  (let* ((hash (py-hash key)) (i (dict-position d key hash)))
    (when i
      (let ((value (aref (py-dict-values d) i)))
        (setf (aref (py-dict-keys d) i) +stop+
              (aref (py-dict-values d) i) nil)
        (decf (py-dict-count d))
        (when (and (> (fill-pointer (py-dict-keys d)) 16)
                   (< (* 2 (py-dict-count d)) (fill-pointer (py-dict-keys d))))
          (dict-compact d))
        (values value t)))))

(defun dict-compact (d)
  (let ((keys (py-dict-keys d)) (values (py-dict-values d)) (copy (make-dict)))
    (loop for k across keys for v across values unless (eq k +stop+) do (dict-set copy k v))
    (setf (py-dict-index d) (py-dict-index copy) (py-dict-keys d) (py-dict-keys copy)
          (py-dict-hashes d) (py-dict-hashes copy) (py-dict-values d) (py-dict-values copy))))

(defun dict-clear (d)
  (let ((fresh (make-dict)))
    (setf (py-dict-index d) (py-dict-index fresh) (py-dict-keys d) (py-dict-keys fresh)
          (py-dict-hashes d) (py-dict-hashes fresh)
          (py-dict-values d) (py-dict-values fresh) (py-dict-count d) 0)))

(defun dict-each (d fn)
  (let ((keys (py-dict-keys d)) (values (py-dict-values d)))
    (loop for i from 0 below (fill-pointer keys)
          for k = (aref keys i)
          unless (eq k +stop+) do (funcall fn k (aref values i)))))

(defun dict-key-list (d)
  (let ((out nil)) (dict-each d (lambda (k v) (declare (ignore v)) (push k out))) (nreverse out)))

(defun dict-equal (x y)
  (and (= (py-dict-count x) (py-dict-count y))
       (block compare
         (dict-each x (lambda (k v)
                        (multiple-value-bind (other found) (dict-get y k)
                          (unless (and found (py-eq v other)) (return-from compare nil)))))
         t)))

(defun dict-iterator (d kind)
  ;; Iterate by position and notice a change of size, as CPython does.
  (let ((i 0) (size (py-dict-count d)))
    (py-iterator
     (lambda ()
       (unless (= size (py-dict-count d))
         (setf size -1)
         (py-error "RuntimeError" "dictionary changed size during iteration"))
       (let ((keys (py-dict-keys d)))
         (loop
           (when (>= i (fill-pointer keys)) (return +stop+))
           (let ((k (aref keys i)) (v (aref (py-dict-values d) i)))
             (incf i)
             (unless (eq k +stop+)
               (return (ecase kind (:keys k) (:values v) (:items (vector k v)))))))))
     "dict_keyiterator")))

;; EGCL's hash tables do not keep insertion order, and a class body
;; must. A table that needs its order has the names, oldest first, in a
;; vector under the key :ORDER. Every other key is a string.

(defun note-order (table name)
  "Record that NAME is about to be added to TABLE."
  (unless (nth-value 1 (gethash name table))
    (let ((order (or (gethash :order table)
                     (setf (gethash :order table) (make-array 8 :adjustable t :fill-pointer 0)))))
      (vector-push-extend name order))))

(defun ordered-names (table)
  "The string keys of TABLE: those with a recorded order first."
  (let ((order (gethash :order table)) (names nil))
    (if (null order)
        (maphash (lambda (k v) (declare (ignore v)) (when (stringp k) (push k names))) table)
        (let ((seen (make-hash-table :test 'equal)))
          (loop for name across order
                do (when (and (nth-value 1 (gethash name table)) (not (gethash name seen)))
                     (setf (gethash name seen) t)
                     (push name names)))
          (when (< (hash-table-count seen) (1- (hash-table-count table)))
            (maphash (lambda (k v) (declare (ignore v))
                       (when (and (stringp k) (not (gethash k seen))) (push k names)))
                     table))))
    (nreverse names)))

(defun dict-from-table (table)
  (let ((d (make-dict)))
    (dolist (k (ordered-names table)) (dict-set d k (gethash k table)))
    d))

(defun make-set (&optional items frozen)
  (let ((s (%make-py-set (make-dict) frozen)))
    (dolist (item items s) (dict-set (py-set-dict s) item t))))

(defun set-count (s) (py-dict-count (py-set-dict s)))
(defun set-contains (s x) (and (dict-position (py-set-dict s) x) t))
(defun set-add (s x) (dict-set (py-set-dict s) x t) nil)
(defun set-items (s) (dict-key-list (py-set-dict s)))
(defun set-subset-p (a b) (every (lambda (x) (set-contains b x)) (set-items a)))

;;; Lists

(defun make-list-from (items)
  ;; Filling a vector of the final size costs a fifth of pushing each item.
  (let* ((n (length items)) (v (make-array (max 4 n) :adjustable t :fill-pointer n)))
    (if (listp items)
        (loop for x in items for i from 0 do (setf (aref v i) x))
        (dotimes (i n) (setf (aref v i) (aref items i))))
    (%py-list v)))

(defun list-from-iterable (x)
  "A new list of the items of X."
  (if (and (py-range-p x) (eql (py-range-step x) 1)
           (typep (py-range-start x) 'fixnum) (typep (py-range-stop x) 'fixnum))
      (let* ((start (py-range-start x)) (n (max 0 (- (py-range-stop x) start)))
             (v (make-array (max 4 n) :adjustable t :fill-pointer n)))
        (dotimes (i n) (setf (aref v i) (+ start i)))
        (%py-list v))
      (make-list-from (cond ((py-list-p x) (py-list-items x))
                            ((simple-vector-p x) x)
                            (t (iterate-list x))))))

(defun py-list (&rest items) (make-list-from items))

(defun list-append (l x) (vector-push-extend x (py-list-items l)) nil)

;;; Iteration

(defun range-length (r)
  (let ((start (py-range-start r)) (stop (py-range-stop r)) (step (py-range-step r)))
    (max 0 (if (plusp step) (ceiling (- stop start) step) (ceiling (- start stop) (- step))))))

(defun py-iter (x)
  (typecase x
    (py-iterator x)
    (py-list (let ((i 0) (items (py-list-items x)))
               (py-iterator (lambda ()
                              (if (< i (length items)) (prog1 (aref items i) (incf i)) +stop+))
                            "list_iterator")))
    (simple-vector (let ((i 0))
                     (py-iterator (lambda () (if (< i (length x)) (prog1 (svref x i) (incf i)) +stop+))
                                  "tuple_iterator")))
    (string (let ((i 0))
              (py-iterator (lambda () (if (< i (length x)) (prog1 (string (char x i)) (incf i)) +stop+))
                           "str_ascii_iterator")))
    ((vector (unsigned-byte 8))
     (let ((i 0)) (py-iterator (lambda () (if (< i (length x)) (prog1 (aref x i) (incf i)) +stop+))
                               "bytes_iterator")))
    (py-range (let ((i (py-range-start x)) (stop (py-range-stop x)) (step (py-range-step x)))
                (py-iterator (lambda ()
                               (if (if (plusp step) (< i stop) (> i stop))
                                   (prog1 i (incf i step))
                                   +stop+))
                             "range_iterator")))
    (py-dict (dict-iterator x :keys))
    (py-set (py-iter (make-list-from (set-items x))))
    (dict-view (dict-iterator (dict-view-dict x) (dict-view-kind x)))
    (t (let ((method (special-method x "__iter__")))
         (cond (method
                (let ((it (call-method method x)))
                  (unless (or (py-iterator-p it) (special-method it "__next__"))
                    (type-fail "iter() returned non-iterator of type '~A'" (type-name it)))
                  it))
               ((special-method x "__getitem__")
                (let ((i 0))
                  (py-iterator (lambda ()
                                 (python-handler-case (prog1 (call-special x "__getitem__" i) (incf i))
                                   (py-raised (c)
                                     (if (instancep (delivered (raised-exception c)) (builtin-type "IndexError"))
                                         +stop+ (resignal c))))))))
               (t (type-fail "'~A' object is not iterable" (type-name x))))))))

(defun generator-of (x)
  "The state of the generator X, or NIL when X is not a generator."
  (and (py-iterator-p x) (py-iterator-generator x)))

(defun py-next (it)
  "Return the next item or +STOP+."
  (cond ((py-iterator-p it)
         (let ((g (py-iterator-generator it)))
           (if (null g)
               (funcall (py-iterator-next it))
               ;; The common resumption of a state machine, as in RUN-STEP.
               ;; Every function between a loop and the generator's code
               ;; costs about as much as that code, so there are none. Its
               ;; state is written once, by its own code at the next yield.
               (let ((step (py-generator-step g)) (resumer *running*))
                 (if (and step (<= 0 (car (py-generator-cell g)))
                          (or (null resumer) (not (running-p g))))
                     (progn
                       (unless (eq (py-generator-outer g) resumer) (setf (py-generator-outer g) resumer))
                       (let ((*running* g))
                         (if (py-generator-plain g)
                             (funcall step nil nil)
                             (guarded-step g nil nil (py-generator-control g)))))
                     (generator-next g))))))
        (t (let ((method (special-method it "__next__")))
             (unless method (type-fail "'~A' object is not an iterator" (type-name it)))
             (python-handler-case (call-method method it)
               (py-raised (c)
                 (if (stop-iteration-p (raised-exception c)) +stop+ (resignal c))))))))

(defun iterate (x fn)
  (typecase x
    (py-list (let ((items (py-list-items x)))
               (loop for i from 0 while (< i (length items)) do (funcall fn (aref items i)))))
    (simple-vector (loop for item across x do (funcall fn item)))
    (t (iterate-iterator (py-iter x) fn))))

;;; Hot loops over iterators live in small named functions. EGCL promotes
;;; those to T2, also in the middle of a long call (OSR), but runs local
;;; closures and large bodies in T1.

(defun iterate-iterator (it fn)
  (loop for item = (py-next it) until (eq item +stop+) do (funcall fn item)))

(defun collect-iterator (it)
  (loop for item = (py-next it) until (eq item +stop+) collect item))

(defun iterate-list (x)
  (typecase x
    (list x)
    ((or py-list simple-vector) (let ((out nil)) (iterate x (lambda (item) (push item out))) (nreverse out)))
    (t (collect-iterator (py-iter x)))))

;;; Text forms

(defvar *repr-active* nil)

(defun float-text (x)
  ;; Shortest round-tripping digits, laid out as CPython's repr.
  (cond ((nan-p x) "nan")
        ((> x most-positive-double-float) "inf")
        ((< x most-negative-double-float) "-inf")
        ((zerop x) (if (minusp (float-sign x)) "-0.0" "0.0"))
        (t
         (multiple-value-bind (digits exponent) (shortest-digits (abs x))
           (let* ((n (length digits)) (decpt exponent)
                  (sign (if (minusp x) "-" "")))
             (if (and (> decpt -4) (<= decpt 16))
                 (concatenate 'string sign
                              (cond ((<= decpt 0)
                                     (format nil "0.~A~A" (make-string (- decpt) :initial-element #\0) digits))
                                    ((>= decpt n)
                                     (format nil "~A~A.0" digits (make-string (- decpt n) :initial-element #\0)))
                                    (t (format nil "~A.~A" (subseq digits 0 decpt) (subseq digits decpt)))))
                 (let ((e (1- decpt)))
                   (format nil "~A~A~:[.~A~;~*~]e~:[+~;-~]~2,'0D" sign (char digits 0) (= n 1)
                           (subseq digits 1) (minusp e) (abs e)))))))))

(defun shortest-digits (x)
  ;; Returns a digit string D and exponent E such that X = 0.D * 10^E.
  (let* ((text (let ((*read-default-float-format* 'double-float)) (prin1-to-string x)))
         (epos (position-if (lambda (c) (find c "eEdD")) text))
         (mantissa (subseq text 0 epos))
         (exp (if epos (parse-integer text :start (1+ epos)) 0))
         (dot (position #\. mantissa))
         (all (remove #\. mantissa))
         (point (+ (or dot (length mantissa)) exp))
         (lead (or (position-if (lambda (c) (char/= c #\0)) all) 0))
         (digits (string-right-trim "0" (subseq all lead))))
    (values (if (zerop (length digits)) "0" digits) (- point lead))))

(defun string-repr (s)
  (let ((quote (if (and (find #\' s) (not (find #\" s))) #\" #\')))
    (with-output-to-string (out)
      (write-char quote out)
      (loop for c across s do
        (cond ((char= c quote) (write-char #\\ out) (write-char c out))
              ((char= c #\\) (write-string "\\\\" out))
              ((char= c #\Newline) (write-string "\\n" out))
              ((char= c #\Tab) (write-string "\\t" out))
              ((char= c #\Return) (write-string "\\r" out))
              ((< (char-code c) 32) (format out "\\x~(~2,'0X~)" (char-code c)))
              ((= (char-code c) 127) (write-string "\\x7f" out))
              ((<= 128 (char-code c) 160) (format out "\\x~(~2,'0X~)" (char-code c)))
              (t (write-char c out))))
      (write-char quote out))))

(defun bytes-repr (b)
  (let ((quote (if (and (find 39 b) (not (find 34 b))) #\" #\')))
    (with-output-to-string (out)
      (write-char #\b out)
      (write-char quote out)
      (loop for code across b for c = (code-char code) do
        (cond ((char= c quote) (write-char #\\ out) (write-char c out))
              ((char= c #\\) (write-string "\\\\" out))
              ((= code 10) (write-string "\\n" out))
              ((= code 9) (write-string "\\t" out))
              ((= code 13) (write-string "\\r" out))
              ((or (< code 32) (>= code 127)) (format out "\\x~(~2,'0X~)" code))
              (t (write-char c out))))
      (write-char quote out))))

(defun address (x) (format nil "0x~(~12,'0X~)" (object-id x)))

(defun complex-text (z)
  ;; CPython: (1+2j), 1j when the real part is positive zero. A part
  ;; that is a whole number prints without ".0".
  (flet ((part (x)
           (let ((text (float-text x)))
             (if (and (> (length text) 2) (string= text ".0" :start1 (- (length text) 2)))
                 (subseq text 0 (- (length text) 2))
                 text))))
    (let ((re (realpart z)) (im (imagpart z)))
      (if (and (zerop re) (plusp (float-sign re)))
          (format nil "~Aj" (part im))
          (format nil "(~A~:[+~;~]~Aj)" (part re) (or (minusp (float-sign im)) (nan-p im)) (part im))))))

(defun py-repr (x)
  (typecase x
    (null "None")
    (symbol (case x (:true "True") (:false "False") (:not-implemented "NotImplemented")
              (:ellipsis "Ellipsis") (t (symbol-name x))))
    (integer (format nil "~D" x))
    (double-float (float-text x))
    (complex (complex-text x))
    (string (string-repr x))
    ((or simple-vector py-list py-dict py-set) (container-repr x))
    ((vector (unsigned-byte 8)) (bytes-repr x))
    (py-type (let ((method (and (py-type-metaclass x) (special-method x "__repr__"))))
               ;; A metaclass can define how its classes print.
               (if (and method (not (eq method (type-lookup (builtin-type "type") "__repr__"))))
                   (str-result (call-method method x))
                   (format nil "<class '~A'>" (qualified-name x)))))
    (py-function (format nil "<function ~A at ~A>" (py-function-qualname x) (address x)))
    (bound-method (format nil "<bound method ~A of ~A>"
                          (let ((f (bound-method-function x)))
                            (if (py-function-p f) (py-function-qualname f) (py-getattr f "__name__")))
                          (py-repr (bound-method-self x))))
    (native-method (format nil "<method '~A'>" (native-method-name x)))
    (function (format nil "<built-in function ~A>" (builtin-name x)))
    (py-range (if (= (py-range-step x) 1)
                  (format nil "range(~D, ~D)" (py-range-start x) (py-range-stop x))
                  (format nil "range(~D, ~D, ~D)" (py-range-start x) (py-range-stop x) (py-range-step x))))
    (py-slice (format nil "slice(~A, ~A, ~A)" (py-repr (py-slice-start x)) (py-repr (py-slice-stop x))
                      (py-repr (py-slice-step x))))
    (py-module (format nil "<module '~A'>" (py-module-name x)))
    (py-iterator (if (py-iterator-generator x)
                     (format nil "<~A object ~A at ~A>" (type-name x)
                             (py-generator-name (py-iterator-generator x)) (address x))
                     (format nil "<~A object at ~A>" (py-iterator-kind x) (address x))))
    (dict-view (format nil "~A(~A)" (type-name x)
                       (py-repr (make-list-from (iterate-list x)))))
    (py-file (format nil "<_io.TextIOWrapper name=~A mode=~A>" (py-repr (py-file-name x)) (py-repr (py-file-mode x))))
    (py-exception
     (let ((method (special-method x "__repr__")))
       (if (eq method (type-lookup (builtin-type "BaseException") "__repr__"))
           (exception-repr x)
           (repr-result (call-method method x)))))
    (py-object
     (let ((method (special-method x "__repr__")))
       (if (and method (not (eq method (type-lookup (builtin-type "object") "__repr__"))))
           (repr-result (call-method method x))
           (default-repr x))))
    (t (format nil "<~A object at ~A>" (type-name x) (address x)))))

(defun repr-result (s)
  (unless (stringp s) (type-fail "__repr__ returned non-string (type ~A)" (type-name s)))
  s)

(defun default-repr (x)
  (format nil "<~A object at ~A>" (qualified-name (py-type-of x)) (address x)))

(defun exception-repr (x)
  (let ((args (py-exception-args x)))
    (format nil "~A(~{~A~^, ~})" (py-type-name (py-type-of x))
            (map 'list #'py-repr args))))

(defun container-repr (x)
  (when (member x *repr-active* :test #'eq)
    (return-from container-repr
      (typecase x (py-list "[...]") (py-dict "{...}") (t "(...)"))))
  (let ((*repr-active* (cons x *repr-active*)))
    (typecase x
      (simple-vector
       (if (= (length x) 1) (format nil "(~A,)" (py-repr (svref x 0)))
           (format nil "(~{~A~^, ~})" (map 'list #'py-repr x))))
      (py-list (format nil "[~{~A~^, ~}]" (map 'list #'py-repr (py-list-items x))))
      (py-dict
       (let ((parts nil))
         (dict-each x (lambda (k v) (push (format nil "~A: ~A" (py-repr k) (py-repr v)) parts)))
         (format nil "{~{~A~^, ~}}" (nreverse parts))))
      (py-set
       (let ((items (mapcar #'py-repr (set-items x))))
         (cond ((py-set-frozen x) (if items (format nil "frozenset({~{~A~^, ~}})" items) "frozenset()"))
               (items (format nil "{~{~A~^, ~}}" items))
               (t "set()")))))))

(defun py-str (x)
  (typecase x
    (string x)
    (py-type (let ((method (and (py-type-metaclass x) (special-method x "__str__"))))
               (if (and method (not (eq method (type-lookup (builtin-type "object") "__str__"))))
                   (str-result (call-method method x))
                   (py-repr x))))
    (py-exception
     (let ((method (special-method x "__str__")))
       (if (eq method (type-lookup (builtin-type "BaseException") "__str__"))
           (exception-str x)
           (str-result (call-method method x)))))
    (py-object
     (let ((method (special-method x "__str__")))
       (if (and method (not (eq method (type-lookup (builtin-type "object") "__str__"))))
           (str-result (call-method method x))
           (py-repr x))))
    (t (py-repr x))))

(defun str-result (s)
  (unless (stringp s) (type-fail "__str__ returned non-string (type ~A)" (type-name s)))
  s)

(defun exception-str (x)
  (let ((args (py-exception-args x)))
    (case (length args)
      (0 "")
      (1 (py-str (svref args 0)))
      (t (py-repr args)))))

(defun exception-text (e)
  (let ((message (python-handler-case (with-python-errors (py-str e))
                   (error () "<exception str() failed>"))))
    (if (zerop (length message))
        (qualified-name (py-type-of e))
        (format nil "~A: ~A" (qualified-name (py-type-of e)) message))))
