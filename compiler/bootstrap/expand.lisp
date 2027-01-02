;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The stage-zero driver compiles expander code on SBCL, never target calls.
(in-package #:egcl.xc)

(defstruct (session (:constructor %session (world)))
  ;; Native lowering copies the session to isolate pools and FASL definitions.
  (expansion-owner (list nil))
  operator-groups inline-imports
  world helper-installer function-publisher native-file-p on-action load-initializer function-removal-p seed-definitions source-macros root compile-conditions
  (layouts (make-hash-table))
  (typed-structures (make-hash-table))
  (layout-order (make-array 8 :adjustable t :fill-pointer 0))
  (place-expanders (make-hash-table))
  (functions (make-hash-table :test #'equal))
  (declarations (make-hash-table))
  (literal-roots (make-array 8 :adjustable t :fill-pointer 0))
  (literal-indices (make-hash-table :test #'eq))
  (string-pool (make-array 8 :adjustable t :fill-pointer 0))
  (symbol-pool (make-array 8 :adjustable t :fill-pointer 0))
  (constants (make-hash-table))
  io-specials special-names load-specials
  (compile-values (make-hash-table))
  (helpers (make-hash-table :test #'equal))
  (helper-generics (make-hash-table :test #'equal))
  generic-installer
  (helper-links (make-hash-table :test #'equal))
  (condition-constructors (make-hash-table))
  (macros (make-hash-table))
  (compiler-macros (make-hash-table :test #'equal))
  (types (make-hash-table))
  (actions (make-array 16 :adjustable t :fill-pointer 0))
  compile-classes publisher-key)

(defstruct (environment (:constructor environment (session &key shadowed notinline)))
  session shadowed notinline inlining macros variables extent local-functions
  function-facts user-declarations declaration-names integer-assertions
  (policy '((speed 1) (safety 1) (debug 1) (space 1) (compilation-speed 1))))

(defvar *source-environment* nil)
(defvar *source-form* nil)

;;; Source tracking. LOAD and COMPILE-FILE bind the namestring of the
;;; file they read and, for each top-level form, its character offset,
;;; which the reader leaves in *FORM-START*, and its number in the file.
;;; A definition records them with its lambda list in EGCL-PORTS, at
;;; once or, in COMPILE-FILE, from a load action at the end of the FASL.
(defvar *definition-file* nil)
(defvar *debug-forms* nil)
(defvar *debug-source* nil)
(defvar *debug-line-start* 0)
(defvar *debug-line* 1)

(defun call-with-file-source (text thunk)
  ;; Do not keep the source text or the reader's form table in a FASL.
  (let ((*debug-source* text) (*debug-line-start* 0) (*debug-line* 1)
        (*source-offsets* (make-hash-table :test #'eq)))
    (with-input-from-string (in text) (funcall thunk in))))

(defun debug-source-line (form)
  ;; Successive statements usually move forward through the same file.
  (let ((offset (and *debug-source* *source-offsets* (gethash form *source-offsets*))))
    (when offset
      (if (< offset *debug-line-start*)
          (decf *debug-line* (count #\Newline *debug-source* :start offset :end *debug-line-start*))
          (incf *debug-line* (count #\Newline *debug-source* :start *debug-line-start* :end offset)))
      (setf *debug-line-start* offset)
      *debug-line*)))

(defun debug-source-column (form)
  (let ((offset (and *debug-source* *source-offsets* (gethash form *source-offsets*))))
    (when offset
      (- offset (or (position #\Newline *debug-source* :end offset :from-end t) -1)))))
(defvar *top-level-offset* nil)
;;; Reversed: the top-level form number, then the subform positions of
;;; enclosing PROGN, EVAL-WHEN, LOCALLY, MACROLET and SYMBOL-MACROLET
;;; forms, after macroexpansion, as SBCL's form paths count them.
(defvar *form-path* nil)
;;; COMPILE-FILE binds a cell collecting the file's notes.
(defvar *definition-notes* nil)
;;; Each top-level form binds a cell for the note of its definition.
(defvar *definition-note* (list nil))
;;; NIL while installing a DEFUN that keeps its arguments: give the
;;; optimizer no Core to promote it to T2 from or to inline it with.
(defvar *retain-definition-core* t)

;; Free variables already reported for the current top-level form.
(defvar *noted-undefined-variables* nil)
(defvar *active-compile-session* nil)

(defun standard-name (s name)
  ;; An external NIL is a hit. Never intern a missing standard name.
  (multiple-value-bind (symbol status)
      (find-symbol name (world-cl-package (session-world s)))
    (unless (eq status :external)
      (error "Unavailable target symbol COMMON-LISP:~A" name))
    symbol))

(defun resident-standard-name (s symbol)
  ;; Only the resident session shares the compiled CL symbols. A private
  ;; bootstrap world must resolve the name against its own package.
  (if (world-resident (session-world s))
      symbol
      (standard-name s (symbol-name symbol))))

(defun install-standard-name-transform (s package)
  ;; Resolve literal names against the linker target. Keep the session
  ;; argument in place and leave dynamic or unavailable names alone.
  (let ((lookup (intern "STANDARD-NAME" package))
        (resolved (intern "RESIDENT-STANDARD-NAME" package))
        (cl (world-cl-package (session-world s))))
    (setf (gethash lookup (session-compiler-macros s))
          (lambda (form env)
            (declare (ignore env))
            (if (and (eq (car form) lookup) (= (length form) 3)
                     (stringp (third form)))
                (multiple-value-bind (symbol status) (find-symbol (third form) cl)
                  (if (eq status :external)
                      (list resolved (second form) (list 'quote symbol))
                      form))
                form)))))

(defun known-constant-p (s form)
  (cond ((symbolp form)
         (or (keywordp form) (eq form t) (null form)
             (nth-value 1 (gethash form (session-constants s)))))
        ((consp form) (and (eq (car form) 'quote) (= 2 (length form))))
        (t t)))

#+(or sbcl egcl-host)
(defvar *target-runtime* nil)

(defun check-target-function-name (s name)
  (unless (or (symbolp name)
              (and (consp name) (eq (car name) (standard-name s "SETF"))
                   (consp (cdr name)) (symbolp (second name)) (null (cddr name))))
    (error 'type-error :datum name :expected-type '(or symbol (cons (eql setf) (cons symbol null)))))
  name)

;; The front end recognizes these CL macros directly, without installing
;; individual expander functions in SESSION-MACROS.
(defun intrinsic-macro-p (name cl)
  (and (symbolp name) (eq name (find-symbol (symbol-name name) cl))
       (member (symbol-name name)
               '("DEFUN" "DEFMACRO" "DEFTYPE" "DEFCONSTANT" "DEFINE-COMPILER-MACRO"
                 "DEFINE-MODIFY-MACRO" "DEFCLASS" "DEFGENERIC" "DEFMETHOD"
                 "DEFINE-CONDITION" "DEFSTRUCT" "DEFSETF" "DEFINE-SETF-EXPANDER"
                 "DEFVAR" "DEFPARAMETER" "DECLAIM" "DEFPACKAGE" "IN-PACKAGE"
                 "LAMBDA" "SETF" "DOLIST" "DOTIMES" "MULTIPLE-VALUE-BIND"
                 "MULTIPLE-VALUE-LIST" "NTH-VALUE" "DEFINE-SYMBOL-MACRO" "LOOP-FINISH"
                 ;; Local macros, global in other implementations.
                 "CALL-METHOD" "PPRINT-POP" "PPRINT-EXIT-IF-LIST-EXHAUSTED")
               :test #'equal)))

(defun target-fboundp (s name)
  (check-target-function-name s name)
  ;; Query this target world, never a same-named function in the host.
  ;; In the running image FBOUNDP of a defined function is a slot read;
  ;; ask it first. The tests below name strings (SYMBOL-NAME, FIND-SYMBOL)
  ;; and read session tables, and only macros and helpers need them.
  (or #+egcl (and (world-resident (session-world s)) (fboundp name))
      (and (or (gethash name (session-macros s))
               (intrinsic-macro-p name (world-cl-package (session-world s)))
               (gethash name (session-helpers s))
               (member name '(car cdr cons list eq not + -)))
           t)
      #+egcl (and (world-resident (session-world s)) (fboundp name))
      ;; Some operators are imported syntax and others are shadowed.
      (and (symbolp name)
           (eq name (find-symbol (symbol-name name) (world-cl-package (session-world s))))
           (special-operator-p (find-symbol (symbol-name name) "COMMON-LISP")))))

(defun package-locks-ignored-p (s)
  ;; EGCL-EXT:*IGNORE-PACKAGE-LOCKS*, bound by WITHOUT-PACKAGE-LOCKS.
  (let ((w (session-world s)))
    (and (world-resident w)
         (let ((flag (target-symbol w "EGCL-EXT" "*IGNORE-PACKAGE-LOCKS*")))
           (and (boundp flag) (symbol-value flag) t)))))

(defun locked-name-p (s name)
  ;; The running image locks COMMON-LISP: no definition of its functions,
  ;; macros or non-variable symbols. The bootstrap defines them itself.
  (let ((base (if (consp name) (second name) name)))
    (and (world-resident (session-world s)) (symbolp base) (symbol-package base)
         (equal (symbol-home (session-world s) base) "COMMON-LISP")
         (not (package-locks-ignored-p s)))))

(defun top-level-unlock (s form)
  ;; For a top-level WITHOUT-PACKAGE-LOCKS or WITH-UNLOCKED-PACKAGES in a
  ;; running image: its body, and the value to bind the flag to while the
  ;; body compiles, as the macros bind it while the body runs.
  (let ((w (session-world s)))
    (when (and (consp form) (symbolp (car form)) (world-resident w))
      (let ((flag (target-symbol w "EGCL-EXT" "*IGNORE-PACKAGE-LOCKS*")))
        (cond ((eq (car form) (target-symbol w "EGCL-EXT" "WITHOUT-PACKAGE-LOCKS"))
               (values (cdr form) t flag))
              ((and (eq (car form) (target-symbol w "EGCL-EXT" "WITH-UNLOCKED-PACKAGES"))
                    (consp (cdr form)) (listp (second form)))
               (values (cddr form)
                       (or (package-locks-ignored-p s)
                           #+egcl (some (lambda (d) (eq (find-package d) (find-package "COMMON-LISP")))
                                        (second form)))
                       flag)))))))

(defun standard-variable-name-p (name)
  ;; The COMMON-LISP symbols that name variables: *EARMUFFED* ones and
  ;; the REPL's history variables.
  (let ((text (symbol-name name)))
    (or (and (> (length text) 1) (char= (char text 0) #\*)
             (char= (char text (1- (length text))) #\*))
        (member text '("+" "++" "+++" "-" "*" "**" "***" "/" "//" "///") :test #'string=))))

(defun package-lock-violation-form (s name what)
  `(,(standard-name s "ERROR")
    ',(target-symbol (session-world s) "EGCL-EXT" "PACKAGE-LOCKED-ERROR")
    :package (,(standard-name s "FIND-PACKAGE") "COMMON-LISP")
    :format-control "~A ~S violates the lock on package COMMON-LISP."
    :format-arguments (list ,what ',name)))

(defun package-lock-violation (s name what)
  (error (target-symbol (session-world s) "EGCL-EXT" "PACKAGE-LOCKED-ERROR")
         :package (symbol-package (if (consp name) (second name) name))
         :format-control "~A ~S violates the lock on package COMMON-LISP."
         :format-arguments (list what name)))

(defun check-function-lock (s name what)
  (when (locked-name-p s name) (package-lock-violation s name what)))

(defun check-variable-lock (s name what)
  (when (and (locked-name-p s name) (not (standard-variable-name-p name)))
    (package-lock-violation s name what)))

(defun target-fmakunbound (s name)
  (check-target-function-name s name)
  (check-function-lock s name "Undefining")
  ;; Keep forwarding cells alive for callers compiled before a later
  ;; redefinition. Previously captured function objects remain callable.
  (let ((link (gethash name (session-helper-links s))))
    (when link (setf (car link) nil)))
  (when (session-function-publisher s) (fmakunbound name))
  (remhash name (session-helper-generics s))
  (remhash name (session-helpers s))
  (when (remhash name (session-macros s))
    (setf (session-source-macros s)
          (remove name (session-source-macros s) :key #'car)))
  name)

;; Expansion sees the current target function itself, not the forwarding
;; closure used by direct calls to a possibly redefined source function.
(defun target-fdefinition (s name)
  (check-target-function-name s name)
  (or #+egcl
      (if (and name (symbolp name))
          (funcall (egcl-prim::library-helper "%NAMED-HELPER") (session-helpers s) name)
          (gethash name (session-helpers s)))
      #-egcl (gethash name (session-helpers s))
      ;; Shared primitives compile directly and need no helper binding.
      (case name
        (car #'car) (cdr #'cdr) (cons #'cons) (list #'list)
        (eq #'eq) (not #'not) (+ #'+) (- #'-))
      (and (world-resident (session-world s)) (fdefinition name))
      (error 'undefined-function :name name)))

(defun target-implementation-type () "Evergreen Common Lisp")

;;; The standard float constants (CLHS 12.1.6). Each is built from an
;;; exact rational, so it is right whatever the reader's rounding. Short
;;; floats are single floats and long floats double floats, as the reader
;;; makes them. PI is the double nearest pi.
(defun float-constants ()
  (flet ((single (r) (float r 1f0)) (double (r) (float r 1d0)))
    (let* ((most-single (single (* (- (expt 2 24) 1) (expt 2 104))))
           (least-single (single (expt 2 -149)))
           (normal-single (single (expt 2 -126)))
           (most-double (double (* (- (expt 2 53) 1) (expt 2 971))))
           (least-double (double (expt 2 -1074)))
           (normal-double (double (expt 2 -1022)))
           (epsilon-single (single (+ (expt 2 -24) (expt 2 -47))))
           (negative-epsilon-single (single (+ (expt 2 -25) (expt 2 -48))))
           (epsilon-double (double (+ (expt 2 -53) (expt 2 -105))))
           (negative-epsilon-double (double (+ (expt 2 -54) (expt 2 -106)))))
      (append
       (loop for prefix in '("SHORT" "SINGLE")
             append (flet ((name (fmt) (format nil fmt prefix)))
                      (list (cons (name "MOST-POSITIVE-~A-FLOAT") most-single)
                            (cons (name "MOST-NEGATIVE-~A-FLOAT") (- most-single))
                            (cons (name "LEAST-POSITIVE-~A-FLOAT") least-single)
                            (cons (name "LEAST-NEGATIVE-~A-FLOAT") (- least-single))
                            (cons (name "LEAST-POSITIVE-NORMALIZED-~A-FLOAT") normal-single)
                            (cons (name "LEAST-NEGATIVE-NORMALIZED-~A-FLOAT") (- normal-single))
                            (cons (name "~A-FLOAT-EPSILON") epsilon-single)
                            (cons (name "~A-FLOAT-NEGATIVE-EPSILON") negative-epsilon-single))))
       (loop for prefix in '("DOUBLE" "LONG")
             append (flet ((name (fmt) (format nil fmt prefix)))
                      (list (cons (name "MOST-POSITIVE-~A-FLOAT") most-double)
                            (cons (name "MOST-NEGATIVE-~A-FLOAT") (- most-double))
                            (cons (name "LEAST-POSITIVE-~A-FLOAT") least-double)
                            (cons (name "LEAST-NEGATIVE-~A-FLOAT") (- least-double))
                            (cons (name "LEAST-POSITIVE-NORMALIZED-~A-FLOAT") normal-double)
                            (cons (name "LEAST-NEGATIVE-NORMALIZED-~A-FLOAT") (- normal-double))
                            (cons (name "~A-FLOAT-EPSILON") epsilon-double)
                            (cons (name "~A-FLOAT-NEGATIVE-EPSILON") negative-epsilon-double))))
       (list (cons "PI" (double (* 7074237752028440 (expt 2 -51)))))))))

(defun new-session (&optional (world (make-world)))
  (let ((s (%session world)))
    (loop for name in '("MOST-POSITIVE-FIXNUM" "MOST-NEGATIVE-FIXNUM" "CALL-ARGUMENTS-LIMIT"
                       "LAMBDA-PARAMETERS-LIMIT" "MULTIPLE-VALUES-LIMIT"
                       "ARRAY-DIMENSION-LIMIT" "ARRAY-TOTAL-SIZE-LIMIT" "CHAR-CODE-LIMIT"
                       "INTERNAL-TIME-UNITS-PER-SECOND")
          ;; Positive 2^62 would overflow before subtracting one on target.
          for value in (list 4611686018427387903 -4611686018427387904 (ash 1 30)
                             (ash 1 30) (ash 1 30)
                             ;; A general vector uses two of the u32 word count for metadata.
                             4294967294 4294967294 #x110000
                             ;; Microseconds, as runtime/src/code/clock.rs reports.
                             1000000)
          do (setf (gethash (standard-name s name) (session-constants s)) value))
    (loop for (name . value) in (float-constants)
          do (setf (gethash (standard-name s name) (session-constants s)) value))
    (setf (gethash (standard-name s "ARRAY-RANK-LIMIT") (session-constants s)) 4096)
    (loop for (name value) in *library-constants*
          do (setf (gethash (standard-name s name) (session-constants s)) value))
    #+(or sbcl egcl-host)
    (when *target-runtime*
      (destructuring-bind (version fingerprint) *target-runtime*
        (setf (gethash (standard-name s "LISP-IMPLEMENTATION-VERSION") (session-helpers s))
              (lambda () (copy-seq version))
              (gethash (intern "%BUILD-FINGERPRINT" (lookup-package world "EGCL-EXT"))
                       (session-helpers s))
              (lambda () (copy-seq fingerprint)))))
    ;; These syntax symbols are shared by the host and the target world.
    ;; Do not import implementation-specific lambda list extensions.
    (setf (gethash (standard-name s "LAMBDA-LIST-KEYWORDS") (session-constants s))
          '(&optional &rest &body &key &whole &environment &aux &allow-other-keys))
    (setf (gethash (standard-name s "LISP-IMPLEMENTATION-TYPE") (session-helpers s))
          #'target-implementation-type)
    ;; EVAL sees the global environment of this compilation, including
    ;; target macros and specials, without inheriting the caller's lexicals.
    (setf (gethash (standard-name s "FDEFINITION") (session-helpers s))
          (lambda (name) (target-fdefinition (or *active-compile-session* s) name))
          (gethash (standard-name s "FBOUNDP") (session-helpers s))
          (lambda (name) (target-fboundp (or *active-compile-session* s) name))
          (gethash (standard-name s "FMAKUNBOUND") (session-helpers s))
          (lambda (name) (target-fmakunbound s name))
          (gethash (standard-name s "SYMBOL-FUNCTION") (session-helpers s))
          (lambda (name)
            (unless (symbolp name) (error 'type-error :datum name :expected-type 'symbol))
            (target-fdefinition (or *active-compile-session* s) name))
          (gethash (standard-name s "PROCLAIM") (session-helpers s))
          (lambda (spec)
            ;; The argument has already been evaluated. Affect subsequent
            ;; compilation in this world, just as a top-level DECLAIM does.
            (let ((session (or *active-compile-session* s)))
              (setf (session-root session)
                    (apply-declarations (session-root session) (list spec)))
              nil))
          (gethash (standard-name s "EVAL") (session-helpers s))
          (lambda (form)
            ;; A macro loaded from another file can evaluate constants
            ;; defined by the current file before they are published.
            (let ((session (or *active-compile-session* s)))
              (if (and #+egcl (world-resident (session-world session))
                       #-egcl nil
                       (definition-form-p session form))
                  ;; A defining form is processed as at top level, as
                  ;; CLHS 3.2.3.1 requires of EVAL; a lambda body would
                  ;; treat DEFCLASS or IN-PACKAGE as a function call.
                  (evaluate-definition session form)
                  (multiple-value-prog1
                      (funcall (compile-helper session nil (list form) (session-root session)))
                    (note-evaluated-definition session form)))))
          (gethash (standard-name s "VALUES") (session-helpers s)) #'values
          (gethash (standard-name s "FUNCALL") (session-helpers s))
          (lambda (fn &rest args) (apply (or (gethash fn (session-helpers s)) fn) args))
          (gethash (standard-name s "APPLY") (session-helpers s)) #'apply
          (gethash (standard-name s "ERROR") (session-helpers s)) #'error)
    (setf (session-io-specials s)
          (append (loop for setting in *initial-special-defaults* collect (standard-name s (car setting)))
                  (loop for name in '("*READTABLE*" "*READ-DEFAULT-FLOAT-FORMAT*" "*RANDOM-STATE*" "*MACROEXPAND-HOOK*"
                                      "*PRINT-PPRINT-DISPATCH*" "*STANDARD-INPUT*"
                                      "*STANDARD-OUTPUT*" "*ERROR-OUTPUT*" "*TERMINAL-IO*"
                                      "*DEBUG-IO*" "*QUERY-IO*" "*TRACE-OUTPUT*")
                        collect (standard-name s name)))
          (session-root s) (environment s))
    (install-environment-helpers s)
    (install-place-helpers s)
    (install-cltl2 s)
    s))

(defun binding-order (s a b)
  (when (or (consp a) (consp b))
    (return-from binding-order
      (and (consp a) (or (atom b) (binding-order s (second a) (second b))))))
  (let ((pa (symbol-home (session-world s) a))
        (pb (symbol-home (session-world s) b)))
    (if (equal pa pb) (string< (symbol-name a) (symbol-name b))
        (string< pa pb))))

(defun call-with-compile-bindings (s fn args)
  ;; Only the outermost helper installs the session defaults. Nested calls
  ;; must observe enclosing LET bindings. PROGV leaves trailing names unbound.
  ;; A method installed by LOAD can run long after its file has returned.
  ;; Resident specials already live in the application and may be rebound.
  (if (or (world-resident (session-world s))
          (eq *active-compile-session* s) (null (session-special-names s)))
      (apply fn args)
      (let ((*active-compile-session* s) (table (session-compile-values s))
            (bound nil) (unbound nil) (values nil))
        #+(or sbcl egcl-host)
        (when (world-package-library (session-world s))
          (push (standard-name s "*PACKAGE*") bound)
          (push (world-current (session-world s)) values))
        (dolist (name (session-special-names s))
          (multiple-value-bind (value present) (gethash name table)
            (if present (progn (push name bound) (push value values))
                (push name unbound))))
        (progv (append bound unbound) values
          (unwind-protect (apply fn args)
            (dolist (name (session-special-names s))
              (if (boundp name) (setf (gethash name table) (symbol-value name))
                  (remhash name table))))))))

;; Session specials already have private host symbols. Give every other
;; name a temporary proxy so even shared CL syntax never binds a host cell.
(defvar *host-progv* nil)

(defun host-binding-name (s symbol)
  (if (member symbol (session-special-names s))
      symbol
      (loop for entry in *host-progv*
            when (and (eq s (first entry)) (eq symbol (second entry)))
              return (third entry))))

(defun call-with-host-progv (s names values thunk)
  (let ((*host-progv* *host-progv*) (keys nil))
    (dolist (symbol names)
      (check-type symbol symbol)
      (when (or (null symbol) (eq symbol t) (keywordp symbol))
        (error "Cannot bind constant ~S" symbol))
      (let ((key (or (host-binding-name s symbol) (make-symbol (symbol-name symbol)))))
        (push (list s symbol key) *host-progv*)
        (push key keys)))
    (progv (nreverse keys) values (funcall thunk))))

(defun host-handlers (s op first rest)
  ;; Translate only built-in condition names. User-defined target classes
  ;; cannot be looked up in the host's class registry.
  (flet ((clause (entry)
           (let ((name (car entry)))
             (cond ((eq name :no-error) entry)
                   ((and (symbolp name)
                         (equal (symbol-home (session-world s) name) "COMMON-LISP")
                         (find-symbol (symbol-name name) :cl))
                    (cons (find-symbol (symbol-name name) :cl) (cdr entry)))
                   (t (error "Unsupported bootstrap handler ~S" name))))))
    (if (eq op 'handler-case)
        (list* op first (mapcar #'clause rest))
        (list* op (mapcar #'clause first) rest))))

(defun host-local-functions (s operator definitions body)
  ;; SBCL recognizes CL:SETF only in compound function names. Keep the
  ;; target accessor itself as the binding key and quoted forms opaque.
  (let ((writer (standard-name s "SETF")))
    (labels ((name (x)
               (if (and (consp x) (eq (car x) writer)) (cons 'setf (cdr x)) x))
             (walk (x)
               (cond ((or (atom x) (eq (car x) 'quote)) x)
                     ((and (eq (car x) 'function) (consp (cdr x))
                           (consp (second x)) (eq (caadr x) writer))
                      (list 'function (name (second x))))
                     (t (mapcar #'walk x)))))
      (if (some (lambda (def) (consp (car def))) definitions)
          (list* operator
                 (loop for (fname . rest) in definitions
                       collect (cons (name fname) (mapcar #'walk rest)))
                 (mapcar #'walk body))
          (list* operator definitions body)))))

#+egcl
(defun compile-helper (s args body &optional env)
  ;; The target compiler owns the installation boundary. During cold
  ;; start, ordinary functions can be lowered before it is installed.
  (let ((install (session-helper-installer s)))
    (unless install (error "No native helper installer in this session"))
    (let ((fn (funcall install s (list* 'lambda args body) (or env (session-root s)))))
      ;; Resident specials already use application bindings. In particular
      ;; a live DEFMETHOD can invoke this entry directly, just as a FASL
      ;; method does, without collecting and reapplying its arguments.
      (if (world-resident (session-world s))
          fn
          (lambda (&rest actuals) (call-with-compile-bindings s fn actuals))))))

#+(or sbcl egcl-host)
(defun compile-helper (s args body &optional env)
  ;; Only expose definitions with a compile-time effect. Do not install
  ;; target function or value bindings in the global host environment.
  ;; Wrap the lambda itself so &OPTIONAL and &KEY initforms share its
  ;; target environment. Compile the factory once per definition.
  (let ((bindings nil) (constants nil) (names nil)
        (body `((function (lambda ,args ,@body)))))
    (maphash (lambda (name fn)
               (declare (ignore fn))
               (push name names))
             (session-helpers s))
    (dolist (name (sort names (lambda (a b) (binding-order s a b))))
      (let ((rest (gensym)))
        (push `(,(if (consp name) (cons 'setf (cdr name)) name) (&rest ,rest)
                      (apply (gethash ',name ',(session-helpers s)) ,rest))
              bindings)))
    (maphash (lambda (name value) (push `(,name ',value) constants))
             (session-constants s))
    ;; Enclosed code may expand local macros during host compilation.
    ;; Give expanders a target view, never the host lexical environment.
    (let* ((env (or env (session-root s)))
           (macros (append (environment-macros env) (session-source-macros s))))
      (when macros
        (let ((seen nil) (locals nil))
          (loop for (name . fn) in macros unless (member name seen)
                do (push name seen)
                   (let ((whole (gensym)) (args (gensym)))
                     (push `(,name (&whole ,whole &rest ,args)
                                    (declare (ignore ,args))
                                    (invoke-expander ',fn ,whole ',env)) locals)))
          (setf body `((macrolet ,locals ,@body))))))
    ;; Expand target control names only inside the compiled host helper.
    ;; Quoted source keeps its target symbols and never receives host macros.
    (when (world-package-library (session-world s))
      (let ((table `(world-plists ',(session-world s))))
        (push `((setf ,(standard-name s "DOCUMENTATION")) (value object kind)
                (store-target-documentation ',(session-world s) object kind value)) bindings)
        (push `((setf ,(standard-name s "SYMBOL-VALUE")) (value name)
                (funcall (gethash ',(standard-name s "SET") ',(session-helpers s)) name value))
              bindings)
        (push `((setf ,(standard-name s "GETHASH")) (value key table &optional default)
                (declare (ignore default))
                (setf (gethash key table) value)) bindings)
        (push `((setf ,(standard-name s "SYMBOL-PLIST")) (value symbol)
                (check-type symbol symbol)
                (check-type value list)
                (setf (gethash symbol ,table) value)) bindings)
        (push `((setf ,(standard-name s "GET")) (value symbol key &optional default)
                (declare (ignore default))
                (check-type symbol symbol)
                (setf (getf (gethash symbol ,table) key) value)) bindings))
      (let ((aliases
              (loop for op in '(when unless dolist dotimes do do* destructuring-bind with-input-from-string with-output-to-string with-open-stream catch throw unwind-protect assert block return return-from ecase multiple-value-bind multiple-value-list multiple-value-prog1 tagbody go)
                    for rest = (gensym)
                    collect `(,(standard-name s (symbol-name op)) (&rest ,rest)
                              (cons ',op ,rest)))))
        (push `(,(standard-name s "PROGV") (names values &body forms)
                 (list 'call-with-host-progv (list 'quote ',s) names values
                       (list* 'lambda nil forms)))
              aliases)
        (dolist (op '("SETF" "ROTATEF" "PUSH" "PUSHNEW" "POP" "INCF" "DECF"))
          (push `(,(standard-name s op) (&whole form &rest args)
                   (declare (ignore args))
                   (host-place-form ',s form ',(or env (session-root s))))
                aliases))
        (dolist (op '(handler-case handler-bind))
          (push `(,(standard-name s (symbol-name op)) (first &rest more)
                   (host-handlers ',s ',op first more))
                aliases))
        (dolist (op '(flet labels))
          (push `(,(standard-name s (symbol-name op)) (definitions &body forms)
                   (host-local-functions ',s ',op definitions forms))
                aliases))
        (dolist (op '("DO-SYMBOLS" "DO-EXTERNAL-SYMBOLS"))
          (push `(,(standard-name s op) (&whole form &rest args)
                   (declare (ignore args))
                   (expand-do-symbols ',s form :host t))
                aliases))
        (push `(,(standard-name s "WITH-COMPILATION-UNIT") (&whole form &rest args)
                 (declare (ignore args))
                 (compilation-unit-form ',s form))
              aliases)
        (push `(,(standard-name s "WITH-STANDARD-IO-SYNTAX") (&body forms)
                 (standard-io-form ',s forms))
              aliases)
        (push `(,(standard-name s "LOOP") (&whole form &rest args)
                 (declare (ignore args))
                 (expand-loop ',s form :host t))
              aliases)
        (push `(,(standard-name s "CHECK-TYPE") (&whole form &rest args)
                 (declare (ignore args))
                 (expand-check-type ',s form :host t))
              aliases)
        (push `(,(standard-name s "TYPEP") (&rest args)
                 (or (constant-type-test ',s args :host t)
                     (error "Unsupported cross-host TYPEP arguments ~S" args)))
              aliases)
        (dolist (name '("TYPECASE" "ETYPECASE"))
          (push `(,(standard-name s name) (&whole form &rest args)
                   (declare (ignore args))
                   (expand-typecase ',s form :host t))
                aliases))
        (setf body `((macrolet ,aliases (locally ,@body))))))
    (let ((form `(lambda ()
                   (flet ,bindings
                     (symbol-macrolet
                         (,@(sort constants (lambda (a b) (binding-order s (car a) (car b))))
                          (,(standard-name s "*FEATURES*") (world-features ',(session-world s))))
                       (locally ,@body))))))
      (multiple-value-bind (factory warnings failed) (compile nil form)
        (declare (ignore warnings))
        (when failed (error "Failed to compile target helper ~S" body))
        (let ((fn (funcall factory)))
          (lambda (&rest actuals) (call-with-compile-bindings s fn actuals)))))))

(defun definition-body (body)
  ;; Declarations may precede or follow the docstring. A final string
  ;; is executable, and a second string starts the executable body.
  (let ((rest body))
    (loop while (and (consp (car rest)) (eq (caar rest) 'declare)) do (pop rest))
    (if (and (stringp (car rest)) (cdr rest))
        (values (append (ldiff body rest) (cdr rest)) (car rest))
        body)))

;; DEFTYPE defaults an unsupplied &OPTIONAL or &KEY parameter to * rather
;; than NIL, unless it names its own default (CLHS DEFTYPE).
(defun deftype-lambda-list (lambda-list)
  ;; A dotted tail is a rest parameter and keeps its place.
  (let ((mode nil) (out nil))
    (loop while (consp lambda-list) do
      (let ((p (pop lambda-list)))
        (push (cond ((member p '(&optional &key)) (setf mode p) p)
                    ((member p lambda-list-keywords) (setf mode nil) p)
                    ((and mode (symbolp p)) (list p ''*))
                    ((and mode (consp p) (null (cdr p))) (list (car p) ''*))
                    (t p))
              out)))
    (nreconc out lambda-list)))

(defun expander-lambda (s lambda-list body compiler-p &optional (name nil namep))
  ;; DESTRUCTURING-BIND here belongs to the driver. The original target
  ;; lambda list is retained for the target compiler in the load action.
  ;; A named definition (DEFMACRO, DEFINE-COMPILER-MACRO, DEFTYPE,
  ;; MACROLET, DEFINE-SETF-EXPANDER) has an implicit block NAME.
  (let ((whole (gensym)) (env (gensym)) (bindings nil) (whole-pattern nil)
        (pattern (copy-list lambda-list)))
    (when (eq (first pattern) '&whole)
      (pop pattern)
      (if (consp (car pattern))
          (setf whole-pattern (pop pattern))
          (push (list (pop pattern) whole) bindings)))
    (let ((tail (member '&environment pattern)))
      (when tail
        (unless (and (second tail) (symbolp (second tail)))
          (error "Missing &environment binding"))
        (push (list (second tail) env) bindings)
        (setf pattern (append (ldiff pattern tail) (cddr tail)))))
    (let ((expansion
            `(destructuring-bind ,pattern
                 ,(if compiler-p
                      `(if (eq (car ,whole) ',(standard-name s "FUNCALL"))
                           (cddr ,whole) (cdr ,whole))
                      `(cdr ,whole))
               ,@(if namep
                     (named-function-body name body 'block)
                     (definition-body body)))))
      `(lambda (,whole ,env)
         (let ,bindings
           ,(if whole-pattern
                `(destructuring-bind ,whole-pattern ,whole ,expansion)
                expansion))))))

(defun build-expander (s lambda-list body compiler-p &optional env (name nil namep))
  ;; Extended LOOP binds LOOP-FINISH to a quoted jump to its own
  ;; exit tag. A nullary local macro with exactly one quoted form
  ;; needs only the literal and the usual argument check.
  (if (and env (not compiler-p) (null lambda-list)
           (consp body) (null (cdr body))
           (consp (car body)) (eq (caar body) 'quote)
           (consp (cdar body)) (null (cddar body)))
      (let ((value (second (car body))))
        (lambda (whole environment)
          (declare (ignore environment))
          (destructuring-bind () (cdr whole) value)))
      (let ((form (if namep
                      (expander-lambda s lambda-list body compiler-p name)
                      (expander-lambda s lambda-list body compiler-p))))
        (compile-helper s (second form) (cddr form) env))))

(defun call-name (s form)
  (cond ((not (consp form)) nil)
        ((eq (car form) (standard-name s "FUNCALL"))
         (let ((fn (second form)))
           (when (and (consp fn) (eq (car fn) 'function)
                      (not (and (consp (second fn)) (eq (car (second fn)) 'lambda))))
             (second fn))))
        ((symbolp (car form)) (car form))))

(defun call-arguments (s form)
  "The argument forms of a call FORM, past FUNCALL's function."
  (if (eq (car form) (standard-name s "FUNCALL")) (cddr form) (cdr form)))

(defun record-action (s form)
  (let ((index (vector-push-extend form (session-actions s))))
    (when (session-on-action s)
      (funcall (session-on-action s) form (1+ index)))))

(defun named-function-body (name body block-operator)
  ;; Keep declarations in lambda scope and parameter initializers
  ;; outside the implicit function block.
  (setf body (definition-body body))
  (let ((decls (loop while (and (consp (car body)) (eq (caar body) 'declare))
                     collect (pop body))))
    (append decls (list (list* block-operator (if (consp name) (second name) name) body)))))

(defun instance-constant-p (value)
  ;; A constant the literal graph cannot hold: a standard object, a
  ;; function, a stream or a readtable, as ACL2's (DEFCONSTANT +OLD+
  ;; (SYMBOL-FUNCTION 'F)) and (DEFCONSTANT *OUR-STANDARD-IO*
  ;; (MAKE-TWO-WAY-STREAM ...)). A compiled file evaluates its
  ;; initializer at load time instead.
  #-egcl (declare (ignore value))
  #-egcl nil
  #+egcl (and (not (numberp value))
              (or (typep value 'standard-object) (functionp value)
                  (streamp value) (readtablep value))))

;;; While COMPILE-FILE runs, a cell that holds the constants whose live
;;; symbols it bound. They are unbound again when the file is compiled:
;;; only LOAD puts a file's constants in the image.
(defvar *file-constants* nil)

(defun install-target-constant (s name value)
  (when (globally-special-p s name) (error "Special variable cannot be a constant: ~S" name))
  (multiple-value-bind (old present) (gethash name (session-constants s))
    (when present
      (cond ((eql old value))
            ;; Keep the first of EQUALP values, as ALEXANDRIA:DEFINE-CONSTANT
            ;; expects; it cannot see this session's table to reuse it.
            ((equalp old value) (setf value old))
            (t (error "Incompatible redefinition of ~S" name)))))
  ;; COMPILE-FILE has its own table and no resident publisher. Only a
  ;; top-level evaluation or LOAD may publish into the live symbol cell.
  ;; A macro expander later in the file may still read the constant with
  ;; SYMBOL-VALUE, so COMPILE-FILE lends an unbound symbol the value
  ;; until the file is compiled (*FILE-CONSTANTS*).
  #+egcl
  (cond ((session-function-publisher s) (set name value))
        ((and *file-constants* (world-resident (session-world s))
              (symbolp name) (not (boundp name)))
         (set name value)
         (push name (car *file-constants*))))
  (setf (gethash name (session-constants s)) value))

(defun document-definition (s name kind doc now loadp)
  ;; Publish with the binding. A COMPILE-FILE action must wait for LOAD.
  (when doc
    (let ((w (session-world s)))
      (when now (store-target-documentation w name kind doc))
      (when (and loadp (world-resident w))
        (record-action s
          (list :initialize
                `(,(intern "%STORE-DOCUMENTATION" (world-package-library w)) ',name ',kind ,doc))))))
  name)

(defun document-variable (s name doc now loadp)
  (document-definition s name (standard-name s "VARIABLE") doc now loadp))

;; A guarded definition publishes only when its enclosing branch runs.
#+egcl
(defun add-nested-constant (name value &optional doc)
  (install-target-constant (resident-session) name value)
  (document-variable (resident-session) name doc t nil))

(defun install-definition (s form now loadp &optional standard-writer)
  (setf form (self-tail-definition s form))
  (destructuring-bind (op name &rest tail) form
    (let ((base (if (and (consp name) (eq (car name) (standard-name s "SETF"))
                         (= 2 (length name))) (second name) name)))
      (unless (and (symbolp base)
                   ;; User code may name a definition with an uninterned
                   ;; symbol, as zip's DEFINE-RECORD does a constant.
                   (or (symbol-package base) (world-resident (session-world s)))
                   (or (null (symbol-package base))
                       standard-writer
                       (and (eq op (standard-name s "DEFMACRO"))
                            (member name (session-seed-definitions s)))
                       ;; Inside WITHOUT-PACKAGE-LOCKS.
                       (and (package-locks-ignored-p s)
                            (equal (symbol-home (session-world s) base) "COMMON-LISP"))
                       (not (member (symbol-home (session-world s) base)
                                    '("COMMON-LISP" "KEYWORD") :test #'equal))))
        (check-function-lock s name "Defining")
        (error "Invalid bootstrap definition name ~S" name)))
    (cond
      ((eq op (standard-name s "DEFCONSTANT"))
       (when (globally-special-p s name) (error "Special variable cannot be a constant: ~S" name))
       ;; Generated ABI files define hundreds of numeric constants.
       ;; An integer already denotes its target value in either compiler.
       (let* ((init (first tail))
              (value (if (integerp init) init
                         (funcall (compile-helper s nil (list init))))))
         (unless (instance-constant-p value)
           (literal-graph (session-world s) value))
         (install-target-constant s name value)))
      ((eq op (standard-name s "DEFUN"))
       (when loadp
         (let ((known (session-functions s)))
           (when (and (eq (gethash name known) :loaded) (session-load-initializer s))
             ;; Retain the first body for earlier load forms and saved
             ;; function objects. The new body has its own immutable slot.
             (let* ((w (session-world s))
                    (pkg (world-package-library w))
                    (private (intern (format nil "%REPLACEMENT-~D"
                                             (incf (world-replacement-count w))) pkg))
                    (base (if (consp name) (second name) name)))
               (record-action s (list* op private (first tail)
                                       (named-function-body name (rest tail) (standard-name s "BLOCK"))))
               (setf form (funcall (session-load-initializer s)
                                   (list (intern "%RESTORE-FUNCTION" pkg)
                                         (list 'quote base) (consp name) (list 'function private))
                                   (1+ (length (session-actions s)))))))
           (setf (gethash name known) :loaded)))
       (when now
         (let ((body (named-function-body name (rest tail) 'block)))
           (if (session-function-publisher s)
               (funcall (session-function-publisher s) s name
                        (funcall (session-helper-installer s) s
                                 (list* 'lambda (first tail) body) nil nil nil name))
               (let ((fn (compile-helper s (first tail) body))
                     (link (gethash name (session-helper-links s))))
                 (setf (gethash name (session-helpers s)) fn)
                 (when link (setf (car link) fn)))))))
      (t
       (let* ((compiler-p (eq op (standard-name s "DEFINE-COMPILER-MACRO")))
              (modify-p (eq op (standard-name s "DEFINE-MODIFY-MACRO")))
              (table (cond (compiler-p (session-compiler-macros s))
                           ((or modify-p (eq op (standard-name s "DEFMACRO"))) (session-macros s))
                           ((eq op (standard-name s "DEFTYPE")) (session-types s))
                           (t (error "Unsupported bootstrap definition ~A" (if (symbolp op) (symbol-name op) op))))))
         (setf (gethash name table)
               (if modify-p (build-modify-expander s tail)
                   (build-expander s (if (eq table (session-types s))
                                         (deftype-lambda-list (first tail))
                                         (first tail))
                                   (rest tail) compiler-p nil name)))
         (when (eq table (session-macros s))
           (let ((old (assoc name (session-source-macros s))))
             (if old (setf (cdr old) (gethash name table))
                 (push (cons name (gethash name table)) (session-source-macros s))))))))
    ;; File bodies are linked before load actions run. After an earlier
    ;; action can remove a binding, make DEFUN visible again at its own
    ;; place in the load sequence. Private library definitions are static.
    (when (and loadp (eq op (standard-name s "DEFUN"))
               (eq name (second form)) (session-function-removal-p s) (session-load-initializer s)
               (public-package-name (session-world s)
                                    (symbol-package (if (consp name) (second name) name))))
      (let ((restore (intern "%RESTORE-FUNCTION" (world-package-library (session-world s)))))
        (record-action s (funcall (session-load-initializer s)
                                  (list restore (list 'quote (if (consp name) (second name) name))
                                        (consp name))
                                  (1+ (length (session-actions s)))))))
    (when loadp (record-action s form))
    (when (and (or (eq op (standard-name s "DEFUN")) (eq op (standard-name s "DEFMACRO")))
               (world-resident (session-world s)))
      (document-definition s name 'function (nth-value 1 (definition-body (rest tail))) now loadp))
    (when (eq op (standard-name s "DEFCONSTANT"))
      (document-variable s name (second tail) now loadp))))

;;; True while a file unit, such as the bundled REPL's libraries or a
;;; --cold-file application, is compiled: its structures register at
;;; load, as a resident LOAD's do, so TYPE-OF, TYPEP, printing and
;;; dispatch know them (eg2-zt7e.76).
(defvar *register-file-structures* nil)

(defun runtime-registration-p (s name)
  ;; Immediate registration needs the MOP helper of a running image.
  (let ((mop (world-mop-package (session-world s))))
    (and mop (gethash (intern name mop) (session-helpers s)) t)))

(defun user-home-p (w name)
  ;; NAME lives in a public package other than the compiler's own.
  (let* ((pkg (symbol-package name)) (home (and pkg (gethash pkg (world-names w)))))
    (and (world-mop-package w) home (eq pkg (gethash home (world-packages w)))
         (not (equal home "EGCL.XC")))))

#+egcl
(defun add-nested-type (name expander)
  ;; A nested definition takes effect when its closure is created. Use
  ;; that same closure when compiling subsequent forms in this image.
  (let ((s (resident-session)))
    (check-new-type-name s name)
    (setf (gethash name (session-types s))
          (lambda (whole env) (declare (ignore env)) (funcall expander whole)))
    expander))

(defun runtime-type-form (s form nested)
  (destructuring-bind (op name lambda-list &rest body) form
    (declare (ignore op))
    (let* ((w (session-world s)) (spec (gensym "SPEC"))
           (expander
             `(,(standard-name s "FUNCTION")
               (lambda (,spec)
                 (,(standard-name s "DESTRUCTURING-BIND")
                  ,(deftype-lambda-list lambda-list)
                  (if (consp ,spec) (cdr ,spec) nil)
                  ,@(named-function-body name body (standard-name s "BLOCK")))))))
      (when nested
        (unless (and (symbolp name) (not (keywordp name))) (error 'program-error))
        (check-function-lock s name "Defining")
        (setf expander
              `(,(intern "ADD-NESTED-TYPE" (lookup-package w "EGCL.XC")) ',name ,expander)))
      `(,(intern "%REGISTER-TYPE" (world-mop-package w)) ',name ,expander))))

(defun register-runtime-type (s form mode loadp)
  ;; COMPILE-FILE also needs an immediate expander so that a later macro
  ;; in this file can ask SUBTYPEP about the new type.
  (let* ((w (session-world s)) (name (second form))
         (later (and loadp (world-resident w) (session-load-initializer s) t))
         (now (and (or mode (and loadp (session-native-file-p s)))
                   (runtime-registration-p s "%REGISTER-TYPE"))))
    (when (and (or now later) (symbolp name)
               (or (user-home-p w name)
                   (and (world-resident w) (null (symbol-package name)))))
      (process-top-level s (runtime-type-form s form nil) now later))))

(defun process-top-forms (s forms mode loadp env &optional parent)
  ;; A DECLAIM in a top-level PROGN or EVAL-WHEN is visible to its
  ;; following siblings, even before control returns to PROCESS-SOURCE.
  ;; PARENT is the form whose tail FORMS is, for each subform's path.
  (let ((global (eq env (session-root s)))
        (index (loop for tail on parent for i from 0 when (eq tail forms) return i)))
    (loop while forms do
      (let* ((form (pop forms)) (scope (if global (session-root s) env))
             (*form-path* (cons index *form-path*)))
        (when index (incf index))
        (unless forms
          (return-from process-top-forms (process-top-level s form mode loadp scope)))
        (process-top-level s form mode loadp scope)))))

(defun special-definition-p (s op)
  (or (eq op (standard-name s "DEFVAR")) (eq op (standard-name s "DEFPARAMETER"))))

(defun declare-target-special (s name)
  ;; Only dedicated target symbols may receive a host proclamation.
  (check-variable-lock s name "Proclaiming special")
  (unless (and (symbolp name) (or (symbol-package name) (world-resident (session-world s)))
               (not (known-constant-p s name))
               (not (member (symbol-home (session-world s) name)
                            '("COMMON-LISP" "KEYWORD") :test #'equal)))
    (error "Invalid special variable ~S" name))
  (unless (member name (session-special-names s))
    #+(or sbcl egcl-host) (proclaim `(special ,name))
    (push name (session-special-names s))
    (setf (session-root s) (apply-declarations (session-root s) `((special ,name))))))

#+egcl
(defun add-nested-variable (name &optional doc)
  ;; DEFVAR of a bound variable, or without a value, only proclaims.
  (declare-target-special (resident-session) name)
  (document-variable (resident-session) name doc t nil))

;;; Defining macros that the front end processes only as top-level forms.
;;; Elsewhere, in a LET or through EVAL, they need top-level processing.
(defun definition-operators (s)
  (mapcar (lambda (name) (standard-name s name))
          '("DEFVAR" "DEFTYPE" "DEFCLASS" "DEFGENERIC" "DEFMETHOD" "DEFSTRUCT"
            "DEFINE-CONDITION" "DEFPACKAGE" "IN-PACKAGE" "DEFSETF" "DEFINE-SETF-EXPANDER"
            "DECLAIM" "DEFINE-MODIFY-MACRO" "DEFINE-COMPILER-MACRO")))

(defun top-level-wrapper-body (s form)
  ;; The subforms of a PROGN, LOCALLY, EVAL-WHEN, MACROLET or
  ;; SYMBOL-MACROLET, which are top-level forms when it is (CLHS 3.2.3.1).
  (let ((op (car form)))
    (cond ((member op (list 'progn (standard-name s "LOCALLY"))) (rest form))
          ((member op (list (standard-name s "EVAL-WHEN") (standard-name s "MACROLET")
                            (standard-name s "SYMBOL-MACROLET")))
           (cddr form)))))

(defun definition-form-p (s form)
  ;; A wrapper defining a macro, constant or parameter must also run its
  ;; subforms in order, so later ones see the definition, as at top level.
  ;; Alone, each of these compiles.
  (and (consp form)
       (or (member (car form) (definition-operators s))
           (some (lambda (x)
                   (or (definition-form-p s x)
                       (and (consp x)
                            (member (car x) (list (standard-name s "DEFMACRO")
                                                  (standard-name s "DEFINE-SYMBOL-MACRO")
                                                  (standard-name s "DEFCONSTANT")
                                                  (standard-name s "DEFPARAMETER"))))))
                 (top-level-wrapper-body s form)))))

;;; EVAL of a defining form: process it at top level in the global
;;; environment, then return what the standard says the macro returns.
#+egcl
(defun evaluate-definition (s form)
  (let ((results (multiple-value-list (evaluate-source form)))
        (op (car form)))
    (cond ((member op (list 'progn (standard-name s "EVAL-WHEN") (standard-name s "LOCALLY")
                            (standard-name s "MACROLET") (standard-name s "SYMBOL-MACROLET")))
           (values-list results))
          ((eq op (standard-name s "DEFCLASS")) (find-class (second form)))
          ((eq op (standard-name s "DEFGENERIC")) (fdefinition (second form)))
          ((member op (list (standard-name s "DEFPACKAGE") (standard-name s "IN-PACKAGE")))
           (find-package (second form)))
          ((member op (list (standard-name s "DEFMETHOD") (standard-name s "DECLAIM")))
           (values-list results))
          (t (second form)))))

#+egcl
(defun add-nested-parameter (name value &optional doc)
  (declare-target-special (resident-session) name)
  (set name value)
  (document-variable (resident-session) name doc t nil))

(defun process-special-definition (s form now loadp env)
  (destructuring-bind (op name &optional (init nil supplied) (doc nil docp)) form
    (let ((parameter (eq op (standard-name s "DEFPARAMETER")))
          (table (session-compile-values s)))
      (when (and parameter (not supplied)) (error "Missing DEFPARAMETER initializer"))
      (when docp (check-type doc string))
      (declare-target-special s name)
      (when (and now supplied)
        (if (world-resident (session-world s))
            (when (or parameter (not (boundp name)))
              (set name (funcall (compile-helper s nil (list init) env))))
            (when (or parameter (not (nth-value 1 (gethash name table))))
              (setf (gethash name table) (funcall (compile-helper s nil (list init) env))))))
      (when loadp
        (pushnew name (session-load-specials s))
        (record-action s form))
      (document-variable s name doc now loadp))))

;;; MAKE-LOAD-FORM (CLHS 3.2.4.4, #769). COMPILE-FILE cannot write a standard
;;; object or structure into a FASL, so each one found in a top-level form
;;; is rebuilt at load time from the forms its MAKE-LOAD-FORM method
;;; returns: a DEFINE-LOAD-FORM-OBJECT top-level form registers them before
;;; the form that uses the object, and each use becomes LOAD-FORM-OBJECT of
;;; the object's ID, under LOAD-TIME-VALUE at top level. One object keeps
;;; one ID for the whole file, so identity is kept.
(defvar *load-form-state* nil)
(defvar *load-form-refs* nil)

(defun load-form-state (s)
  ;; (SESSION KEY COUNTER TABLE), one per COMPILE-FILE session.
  (unless (eq (first *load-form-state*) s)
    (setf *load-form-state*
          (list s (format nil "~36R-~36R" (get-universal-time) (random 1000000000))
                0 (make-hash-table :test 'eq))))
  *load-form-state*)

(defun load-form-rewrite (s form mode loadp env)
  (let* ((state (load-form-state s))
         (ref-symbol (target-symbol (session-world s) "EGCL-MOP" "LOAD-FORM-OBJECT"))
         (define-symbol (target-symbol (session-world s) "EGCL-MOP" "DEFINE-LOAD-FORM-OBJECT"))
         (ltv (standard-name s "LOAD-TIME-VALUE")))
    (labels ((id (x)
               (or (gethash x (fourth state))
                   (let ((id (format nil "~A-~D" (second state) (incf (third state))))
                         (maker (standard-name s "MAKE-LOAD-FORM")))
                     (setf (gethash x (fourth state)) id)
                     (unless (or (named-class-p x) (fboundp maker))
                       (error "~S has no MAKE-LOAD-FORM method to put it in a compiled file" x))
                     (multiple-value-bind (create initialize)
                         (if (named-class-p x)
                             (list (standard-name s "FIND-CLASS") (list 'quote (class-name x)))
                             (funcall maker x))
                       ;; Both forms need their own dependencies in encounter
                       ;; order. A cycle through an initializer is legal,
                       ;; while a cycle of creation forms alone is not.
                       (let* ((*load-form-refs* nil)
                              (make (walk create nil))
                              (before (remove-duplicates (reverse *load-form-refs*) :test #'equal :from-end t))
                              (*load-form-refs* nil)
                              (init (when initialize (walk initialize nil)))
                              (needs (remove id (remove-duplicates (reverse *load-form-refs*)
                                                                  :test #'equal :from-end t)
                                             :test #'equal)))
                         (process-top-level
                          s `(,define-symbol ,id (lambda () ,make)
                                             ,(when init `(lambda () ,init))
                                             ',needs ',before)
                          mode loadp env)))
                     id)))
             (ref (x top)
               (let ((call `(,ref-symbol ,(id x))))
                 (push (id x) *load-form-refs*)
                 (if top (list ltv call) call)))
             (data (x)
               ;; A constant with objects in it, built at load time.
               (cond ((load-form-object-p x) (ref x nil))
                     ((not (load-form-tree-p x)) (list 'quote x))
                     ((consp x) (list (standard-name s "CONS") (data (car x)) (data (cdr x))))
                     ((hash-table-p x)
                      (let ((table (gensym "TABLE")) (test (hash-table-test x)))
                        `(,(standard-name s "LET")
                          ((,table (,(standard-name s "MAKE-HASH-TABLE")
                                    ,(target-symbol (session-world s) "KEYWORD" "TEST")
                                    (quote ,(if (member (symbol-name test) '("EQ" "EQL" "EQUAL" "EQUALP")
                                                        :test #'string=)
                                                (standard-name s (symbol-name test))
                                                test)))))
                          ,@(loop for k being the hash-keys of x using (hash-value v)
                                  collect `(,(standard-name s "SETF")
                                            (,(standard-name s "GETHASH") ,(data k) ,table)
                                            ,(data v)))
                          ,table)))
                     (t (cons (standard-name s "VECTOR") (map 'list #'data x)))))
             (walk (x top)
               (when (and (consp x) (eq (car x) (standard-name s "DEFMETHOD")))
                 (setf x (method-class-specializers x)))
               (cond ((load-form-object-p x) (ref x top))
                     ((atom x) x)
                     ((eq (car x) 'quote)
                      (if (and (consp (cdr x)) (load-form-tree-p (second x)))
                          (if top (list ltv (data (second x))) (data (second x)))
                          x))
                     (t (let ((out nil) (tail x))
                          (loop while (consp tail) do
                            (push (walk (car tail) top) out)
                            (setf tail (cdr tail)))
                          (let ((result (nreverse out)))
                            (when tail (setf (cdr (last result)) (walk tail top)))
                            result))))))
      (walk form t))))

(defparameter *definition-kinds*
  '(("DEFUN" . :function) ("DEFMACRO" . :macro) ("DEFGENERIC" . :generic-function)
    ("DEFMETHOD" . :method) ("DEFVAR" . :variable) ("DEFPARAMETER" . :variable)
    ("DEFCONSTANT" . :constant) ("DEFCLASS" . :class) ("DEFSTRUCT" . :structure)
    ("DEFINE-CONDITION" . :condition) ("DEFTYPE" . :type)
    ("DEFINE-COMPILER-MACRO" . :compiler-macro) ("DEFSETF" . :setf-expander)
    ("DEFINE-SETF-EXPANDER" . :setf-expander) ("DEFINE-MODIFY-MACRO" . :macro)
    ("DEFINE-METHOD-COMBINATION" . :method-combination) ("DEFPACKAGE" . :package)
    ("DEFINE-SYMBOL-MACRO" . :symbol-macro)))

(defun definition-recorder ()
  ;; EGCL-PORTS defines it after ASDF in the bundled image.
  (let ((f (and (find-package "EGCL-PORTS") (find-symbol "%NOTE-DEFINITIONS" "EGCL-PORTS"))))
    (and f (fboundp f) f)))

(defun plain-tree-p (x depth)
  (if (consp x)
      (and (plusp depth) (plain-tree-p (car x) (1- depth)) (plain-tree-p (cdr x) (1- depth)))
      (typep x '(or symbol number character string))))

(defun recorded-lambda-list (list)
  ;; Defaults may hold objects a FASL literal cannot; keep only names.
  (cond ((plain-tree-p list 200) list)
        ((consp list)
         (loop for tail on list
               collect (let ((p (car tail)))
                         (cond ((symbolp p) p)
                               ((and (consp p) (symbolp (car p))) (car p))
                               ((and (consp p) (consp (car p)) (consp (cdar p)) (symbolp (cadar p)))
                                (cadar p))
                               (t '|...|)))
               while (consp (cdr tail))))))

(defun method-note-key (s form)
  ;; (DEFMETHOD name qualifier* specialized-lambda-list . body) gives
  ;; (name qualifiers specializers) and the unspecialized lambda list.
  (let ((rest (cddr form)) (qualifiers nil))
    (loop while (and (consp rest) (car rest) (atom (car rest))) do (push (pop rest) qualifiers))
    (let ((list (car rest)) (specializers nil) (plain nil) (required t))
      (unless (and (consp rest) (listp list)) (return-from method-note-key nil))
      (loop for tail on list for p = (car tail) do
        (when (member p lambda-list-keywords) (setf required nil))
        (cond ((and required (consp p))
               (let ((spec (second p)))
                 (push (if (and (consp spec) (eq (car spec) (standard-name s "EQL")))
                           (let ((x (second spec)))
                             (list 'eql (if (and (consp x) (eq (car x) 'quote)) (second x) x)))
                           spec)
                       specializers)
                 (push (car p) plain)))
              (t (when required (push t specializers)) (push p plain)))
        (unless (listp (cdr tail)) (return)))
      (values (list (second form) (nreverse qualifiers) (nreverse specializers))
              (nreverse plain)))))

(defun definition-debug (env form)
  ;; The DEBUG quality in effect, as the definition's own OPTIMIZE
  ;; declarations leave it.
  (let ((level (or (second (assoc 'debug (environment-policy env))) 1)))
    (dolist (x (and (consp form) (consp (cdr form)) (consp (cddr form)) (cdddr form)) level)
      (cond ((stringp x))
            ((and (consp x) (eq (car x) 'declare))
             (dolist (spec (cdr x))
               (when (and (consp spec) (eq (car spec) 'optimize))
                 (dolist (q (cdr spec))
                   (cond ((eq q 'debug) (setf level 3))
                         ((and (consp q) (eq (car q) 'debug) (integerp (second q)))
                          (setf level (second q))))))))
            (t (return level))))))

(defun source-tracking-p (env form)
  ;; EGCL-EXT:*SOURCE-TRACKING-POLICY*: T, NIL or (DEBUG n).
  (let* ((var (and (find-package "EGCL-EXT") (find-symbol "*SOURCE-TRACKING-POLICY*" "EGCL-EXT")))
         (policy (if (and var (boundp var)) (symbol-value var) t)))
    (cond ((null policy) nil)
          ((and (consp policy) (string= (symbol-name (car policy)) "DEBUG") (integerp (second policy)))
           (>= (definition-debug env form) (second policy)))
          (t t))))

(defun definition-note (s form env)
  ;; (KIND NAME LAMBDA-LIST FILE OFFSET PATH DEBUGP) for a defining form.
  (let* ((op (and (consp form) (consp (cdr form)) (car form)))
         (kind (and op (symbolp op)
                    (let ((entry (assoc (symbol-name op) *definition-kinds* :test #'string=)))
                      (and entry (eq op (standard-name s (car entry))) (cdr entry))))))
    (when (and kind (world-resident (session-world s)) (definition-recorder))
      (let ((name (second form)) (lambda-list nil))
        (case kind
          ((:function :macro :generic-function :type :compiler-macro)
           (setf lambda-list (and (consp (cddr form)) (third form))))
          (:structure (setf name (if (consp name) (car name) name)))
          (:package (setf name (string name)))
          (:method (multiple-value-setq (name lambda-list) (method-note-key s form))))
        (when (and name (listp lambda-list))
          (let ((sourcep (and *definition-file* (source-tracking-p env form))))
            (list kind name (recorded-lambda-list lambda-list)
                  (and sourcep *definition-file*) (and sourcep *top-level-offset*)
                  (and sourcep (reverse *form-path*))
                  (and (member kind '(:function :method)) (>= (definition-debug env form) 2) t))))))))

;;; At DEBUG 2 or more a DEFUN keeps the values of its parameters on
;;; entry for EGCL-EXT:FRAME-ARGUMENTS: it binds EGCL-PORTS's
;;; *FRAME-ARGUMENTS* around its body, which also keeps its frame.
(defun lambda-list-variables (list)
  (let ((state :required) (vars nil))
    (loop for tail on list for p = (car tail) do
      (cond ((member p '(&optional &rest &body &key &aux)) (setf state p))
            ((member p lambda-list-keywords))
            ((eq state '&aux))
            ((symbolp p) (push p vars))
            ((and (consp p) (symbolp (car p))) (push (car p) vars))
            ((and (consp p) (consp (car p)) (consp (cdar p)) (symbolp (cadar p)))
             (push (cadar p) vars)))
      (unless (listp (cdr tail)) (return)))
    (nreverse vars)))

(defun retryable-debug-body (s args declarations key body)
  ;; Give each attempt fresh lexical cells. A THROW to this activation
  ;; runs intervening cleanups before GO starts the next attempt. A
  ;; normal return transfers the entire values packet past the CATCH.
  (let ((frames (find-symbol "*RETRY-FRAMES*" "EGCL-PORTS")))
    (if (and frames
             (every (lambda (arg)
                      (and (symbolp arg) (not (member arg lambda-list-keywords))
                           (not (globally-special-p s arg))))
                    args)
             (not (loop for spec in (declaration-specs declarations)
                        thereis (and (member (car spec) '(special dynamic-extent))
                                     (intersection args (cdr spec))))))
        (let ((done (gensym)) (start (gensym)))
          `((let ((,frames (cons ,key ,frames)))
              (block ,done
                (tagbody
                   ,start
                   (catch ,key
                     (return-from ,done
                       (let ,(loop for arg in args collect (list arg arg))
                         ,@body)))
                   (go ,start))))))
        body)))

(defun debug-arguments-definition (s form env)
  (let ((var (and (find-package "EGCL-PORTS") (find-symbol "*FRAME-ARGUMENTS*" "EGCL-PORTS"))))
    (if (and var (world-resident (session-world s))
             (consp form) (eq (car form) (standard-name s "DEFUN"))
             (consp (cdr form)) (consp (cddr form)) (listp (third form))
             (>= (definition-debug env form) 2))
        (destructuring-bind (op name lambda-list &rest body) form
          (let ((head nil))
            (loop while (or (and (stringp (car body)) (cdr body))
                            (and (consp (car body)) (eq (caar body) 'declare)))
                  do (push (pop body) head))
            ;; The lexical marker identifies this activation even when
            ;; an inner LET shadows a parameter or the DEFUN recurses.
            (let ((marker (and (= (definition-debug env form) 3)
                               (find-symbol "%DEBUG-SCOPE" "EGCL-PORTS"))))
              (when marker
                (setf *debug-forms* (list (source-cons-set form) 0
                                          (and (source-tracking-p env form) *definition-file*))
                      body (retryable-debug-body
                            s lambda-list head var `((let ((,marker ,var)) ,@body))))))
            `(,op ,name ,lambda-list ,@(nreverse head)
                  (,(standard-name s "LET")
                   ((,var (cons (list* ',name ,@(lambda-list-variables lambda-list) nil) ,var)))
                   ,@body))))
        form)))

(defun record-definition-note (note mode loadp)
  (when (and loadp *definition-notes*) (push note (car *definition-notes*)))
  (when (or mode (not *definition-notes*))
    (let ((recorder (definition-recorder)))
      (when recorder (funcall recorder (list note))))))

(defun call-with-eval-source (thunk)
  ;; EVAL attributes definitions to EGCL-EXT:*SOURCE-FILE* and
  ;; *SOURCE-POSITION*, as when Swank compiles an editor region.
  (flet ((ext (name)
           (let ((var (and (find-package "EGCL-EXT") (find-symbol name "EGCL-EXT"))))
             (and var (boundp var) (symbol-value var)))))
    (let* ((file (ext "*SOURCE-FILE*"))
           (*definition-file* (and file (if (pathnamep file) (namestring file) file)))
           (*top-level-offset* (and file (ext "*SOURCE-POSITION*")))
           (*form-path* nil))
      (funcall thunk))))

(defun note-evaluated-definition (s form)
  ;; EVAL compiles a DEFUN or DEFMACRO as an ordinary form.
  (when (and (consp form) (symbolp (car form)))
    (call-with-eval-source
     (lambda ()
       (let ((note (definition-note s form (session-root s))))
         (when note (record-definition-note note t nil)))))))

(defun invalid-package-option (option)
  #+egcl
  (funcall (egcl-prim::library-helper "%PROGRAM-ERROR")
           (format nil "Invalid or conflicting DEFPACKAGE option ~S" option))
  #-egcl
  (locally (declare (ignore option)) (error 'program-error)))

(defun check-package-options (options)
  ;; Check names before resolving imports or changing a live package.
  ;; EXPORT may overlap the shadow and import sets, but not INTERN.
  (let ((owners (make-hash-table :test 'equal)) (size nil) (doc nil))
    (dolist (option options)
      (let ((key (car option)) (args (cdr option)))
        (case key
          (:documentation
           (unless (and (not doc) (= (length args) 1) (stringp (car args)))
             (invalid-package-option option))
           (setf doc t))
          (:size
           (unless (and (not size) (= (length args) 1) (integerp (car args)) (>= (car args) 0))
             (invalid-package-option option))
           (setf size t))
          ((:shadow :intern :import-from :shadowing-import-from)
           (dolist (item (if (member key '(:import-from :shadowing-import-from)) (cdr args) args))
             (let* ((name (string item)) (old (gethash name owners)))
               (when (and old (not (eq old key))) (invalid-package-option option))
               (setf (gethash name owners) key))))
          (:local-nicknames
           (dolist (pair args)
             (unless (and (consp pair) (consp (cdr pair)) (null (cddr pair))
                          (every (lambda (x) (or (symbolp x) (stringp x) (characterp x))) pair))
               (invalid-package-option option))))
          ((:use :export :nicknames))
          (otherwise (invalid-package-option option)))))
    (when (assoc :intern options)
      (dolist (option options)
        (when (eq (car option) :export)
          (dolist (item (cdr option))
            (when (eq (gethash (string item) owners) :intern)
              (invalid-package-option option))))))))

(defun new-compilation-unit (&optional implicit)
  ;; EGCL::*COMPILATION-UNIT*: (VARIABLES CALLS DEFINED STATS PLACES
  ;; IMPLICIT). See CHECK-UNIT in diagnostics.lisp. An IMPLICIT unit is
  ;; the REPL's around one form: units inside it are outermost, so their
  ;; warnings are reported where the user's handlers can see them.
  (list nil nil nil (list 0 0) nil implicit))

(defvar *check-original* nil)
;;; Form -> its expansion by a global macro, for one form as read. The
;;; diagnostics walk (diagnostics.lisp) expands each macro call before the
;;; compiler does; the compiler reuses that expansion, so a macro runs
;;; once per compilation as it would without the walk.
(defvar *expansion-memo* nil)
;;; MACROLET definition -> its expander, for one form as read, shared the
;;; same way: building one compiles its body.
(defvar *expander-memo* nil)

(defun process-read-form (s input &rest args)
  ;; INPUT comes from a reader, EVAL or the REPL: it is user code of its
  ;; own, even inside a form being loaded that runs COMPILE-FILE.
  (let* ((*check-original* nil)
         (user #+egcl (user-code-p s) #-egcl nil)
         (*expansion-memo* (and user (make-hash-table :test #'eq)))
         (*expander-memo* (and user (make-hash-table :test #'eq))))
    (apply #'process-top-level s input args)))

(defun process-top-level (s input &optional mode (loadp t) (env (session-root s)))
  ;; The outermost call gets a form as read. Remember its conses, the
  ;; user's code, for diagnostics.lisp; the top-level forms the compiler
  ;; makes from it (a DEFSTRUCT's definitions, a macro's PROGN) are
  ;; processed inside and are not the user's.
  #+egcl
  (when (and (null *check-original*) (user-code-p s))
    (return-from process-top-level
      (let ((*check-original* (make-hash-table :test #'eq)))
        (note-original input)
        (process-top-level s input mode loadp env))))
  (let ((*definition-note* (list nil)))
    (multiple-value-prog1 (process-top-level-form s input mode loadp env)
      (let ((note (car *definition-note*)))
        (when note (record-definition-note note mode loadp))))))

(defun process-top-level-form (s input mode loadp env)
  ;; The body of a top-level WITHOUT-PACKAGE-LOCKS stays at top level,
  ;; compiled and run with the lock ignored.
  (multiple-value-bind (body unlock flag) (top-level-unlock s input)
    (when flag
      (return-from process-top-level-form
        (progv (list flag) (list unlock)
          (process-top-forms s body mode loadp env input)))))
  (when (and (consp input) (eq (car input) (standard-name s "DEFMETHOD")))
    (setf input (method-class-specializers input))
    ;; COMPILE-FILE cannot evaluate an EQL specializer form; load can.
    (let ((later (and (session-native-file-p s) (not (session-function-publisher s))
                      (load-time-eql-method s input))))
      (when later (setf input later))))
  ;; A compiled file rebuilds the objects in it with MAKE-LOAD-FORM.
  #+egcl
  (when (and loadp (session-native-file-p s) (load-form-tree-p input))
    (setf input (load-form-rewrite s input mode loadp env)))
  (let* ((*source-form* (if (and *source-offsets* (gethash input *source-offsets*))
                            input *source-form*))
         (*source-environment* env)
         (*noted-undefined-variables* nil)
         (expanded (expand-for-core input env :compiler-macros nil))
         (*debug-forms* nil)
         (form (debug-arguments-definition s expanded env))
         (*retain-definition-core* (and *retain-definition-core* (eq form expanded)))
         (op (and (consp form) (car form))) (w (session-world s)))
    ;; Report the user's mistakes before compiling (diagnostics.lisp):
    ;; only inside a compilation unit (COMPILE, COMPILE-FILE, LOAD,
    ;; WITH-COMPILATION-UNIT or a REPL form), so building an image from
    ;; the libraries reports nothing.
    #+egcl (when (and (user-code-p s) (check-unit)) (check-top-level-form s input expanded env))
    ;; A macro that expands to a definition records it here too.
    (setf (car *definition-note*)
          (or (definition-note s form env) (and (not (eq form input)) (definition-note s input env))))
    (cond
      ((eq op (standard-name s "DEFINE-SYMBOL-MACRO"))
       (let ((init (symbol-macro-definition s form)))
         (install-symbol-macro s (second form) (third form))
         (when loadp (record-action s (list :initialize init)))
         (second form)))
      ((eq op 'progn)
       (process-top-forms s (cdr form) mode loadp env form))
      ((scope-operator-p s op)
       (multiple-value-bind (inner body) (scope-body env form)
         (loop while (and (consp (first body)) (eq (caar body) 'declare)) do (pop body))
         (process-top-forms s body mode loadp inner form)))
      ((eq op (standard-name s "EVAL-WHEN"))
       (let* ((situations (second form))
              (now (or (and loadp (or (member :compile-toplevel situations)
                                      (member (standard-name s "COMPILE") situations)))
                       (and mode (or (member :execute situations)
                                     (member (standard-name s "EVAL") situations)))))
              (later (and loadp (or (member :load-toplevel situations)
                                    (member (standard-name s "LOAD") situations)))))
         (when (or now later)
           (process-top-forms s (cddr form) now later env form))))
      ((eq op (cltl2-name s "DEFINE-DECLARATION"))
       (destructuring-bind (operator name args &rest body) form
         (declare (ignore operator))
         (setf (gethash name (session-declarations s)) (compile-helper s args body))
         (when loadp (record-action s form))))
      ((and (world-mop-package w) (eq op (standard-name s "DEFCLASS")))
       (check-new-type-name s (second form))
       (register-class s form mode loadp env)
       ;; DEFCLASS returns the class (CLHS).
       (when (and mode (session-function-publisher s))
         (funcall 'find-class (second form) nil)))
      ((and (world-mop-package w) (eq op (standard-name s "DEFGENERIC")))
       (when (and mode (session-helper-installer s)) (register-generic s form t))
       (when loadp (register-generic s form nil))
       ;; :GENERIC-FUNCTION-CLASS: the generic becomes an instance of it (#780).
       (let ((class (assoc :generic-function-class (cdddr form))))
         (when class
           (process-top-level s `(,(target-symbol w "EGCL-MOP" "SET-GENERIC-FUNCTION-CLASS")
                                  ',(second form) ',(second class))
                              mode loadp env)))
       (when (and mode (session-function-publisher s))
         (target-fdefinition s (second form))))
      ((and (world-mop-package w) (eq op (standard-name s "DEFMETHOD")))
       (prog1 (when (and mode (session-helper-installer s))
                (register-method s (second form) (cddr form) t))
         (when loadp (register-method s (second form) (cddr form) nil))))
      ((and (world-condition-package w) (eq op (standard-name s "DEFINE-CONDITION")))
       (check-new-type-name s (second form))
       (register-condition s form loadp (and mode (session-helper-installer s)))
       (second form))
      ((and (eq op (standard-name s "DEFSTRUCT")) (structure-printer-option (second form)))
       ;; :PRINT-FUNCTION and :PRINT-OBJECT become a PRINT-OBJECT method
       ;; after the structure; without an argument, the default printer.
       (destructuring-bind (head &rest body) (cdr form)
         (let* ((option (structure-printer-option head))
                (name (car head))
                (stripped (list* op (cons name (remove option (cdr head) :test #'eq)) body))
                (printer (and (consp option) (cdr option) (second option))))
           (process-top-level s stripped mode loadp env)
           (when (and printer (world-mop-package w))
             (let ((object (make-symbol "OBJECT")) (stream (make-symbol "STREAM")))
               (process-top-level
                s `(,(standard-name s "DEFMETHOD") ,(standard-name s "PRINT-OBJECT")
                    ((,object ,name) ,stream)
                    (,(standard-name s "FUNCALL") (function ,printer) ,object ,stream
                     ,@(when (eq (car option) :print-function) '(0))))
                mode loadp env)))
           name)))
      ((eq op (standard-name s "DEFSTRUCT"))
       (when (and (or mode (not loadp)) (not (session-helper-installer s)))
         (error "Compile-time DEFSTRUCT execution is not available"))
       (let* ((layouts (session-layouts s))
              (plan (structure-plan w form layouts (session-typed-structures s)))
              (name (getf plan :name)))
         (when (getf plan :storage)
           (register-structure-plan s plan t)
           (when (and loadp (session-native-file-p s))
             (record-action s (list :layout plan)))
           (dolist (definition (vector-structure-definitions w plan))
             (install-definition s definition mode loadp))
           (return-from process-top-level-form name))
         (check-new-type-name s name)
         (register-structure-plan s plan (session-helper-installer s))
         (when (and loadp (session-native-file-p s))
           (record-action s (list :layout plan)))
         (dolist (definition (structure-definitions w plan))
           (install-definition s definition mode loadp)
           (install-private-reader s w name definition))
         ;; Let code dispatch on and test the structure at run time:
         ;; register its lineage with a compiled type test, immediately
         ;; in the REPL and as a load action in resident LOAD and
         ;; COMPILE-FILE. Previews and bootstrap builds do not. The
         ;; library and compiler structures are never specializers.
         (let ((later (and loadp (or (world-resident w) *register-file-structures*)
                           (session-load-initializer s) t))
               (now (and mode (runtime-registration-p s "%REGISTER-STRUCTURE"))))
           (when (and (or now later)
                      (or (user-home-p w name)
                          (and (world-resident w) (null (symbol-package name)))))
             (let* ((mop (world-mop-package w))
                    (object (make-symbol "OBJECT"))
                    (body (list '%structure-p name object))
                    ;; COMPILE-FILE has no publisher for private DEFUNs.
                    ;; An immediate initializer needs its own predicate.
                    (local (and now (not (session-function-publisher s))))
                    (test (if local
                              (list 'lambda (list object) body)
                              (intern (format nil "%STRUCTURE-TEST-~D-~A"
                                              (incf (world-replacement-count w)) name)
                                      mop))))
               (unless local
                 (install-definition s (list (standard-name s "DEFUN") test (list object) body)
                                     now later))
               (process-top-level s (list (intern "%REGISTER-STRUCTURE" mop)
                                          (list 'quote name)
                                          (list 'quote (structure-lineage layouts name))
                                          (list (standard-name s "FUNCTION") test)
                                          ;; Like the constructor, relocate the ID when a FASL loads.
                                          (list '%structure-layout name)
                                          ;; EVAL-WHEN may register before the accessors
                                          ;; have been linked. Keep their function names.
                                          (list 'quote
                                                (loop for slot in (getf plan :slots)
                                                      for access = (getf slot :accessor)
                                                      collect
                                                      (list (getf slot :name) access
                                                            (unless (getf slot :read-only)
                                                              (list (standard-name s "SETF")
                                                                    access)))))
                                          ;; #S builds one with the keyword constructor.
                                          (list 'quote
                                                (let ((ctor (find '&key (getf plan :constructors)
                                                                  :key (lambda (c) (first (getf c :lambda-list))))))
                                                  (and ctor (getf ctor :name))))
                                          ;; ALLOCATE-INSTANCE bypasses user constructors and initforms.
                                          (list 'lambda nil
                                                (list* '%allocate-structure name
                                                       (make-list (length (getf plan :slots))))))
                                  now later))))
         name))
      ((or (eq op (standard-name s "DEFSETF"))
           (eq op (standard-name s "DEFINE-SETF-EXPANDER")))
       (install-place-definition s form loadp))
      ((special-definition-p s op)
       (process-special-definition s form mode loadp env))
      ((eq op (standard-name s "DECLAIM"))
       (setf (session-root s) (apply-declarations (session-root s) (cdr form)))
       (when loadp (record-action s form)))
      ((eq op (standard-name s "DEFPACKAGE"))
       (let ((options (cddr form)))
         (check-package-options options)
         (flet ((names (key)
                  (loop for (option . symbols) in options when (eq key option)
                        append (mapcar #'string symbols)))
                (imports (key)
                  (loop for (option . args) in options when (eq key option) append
                    (let ((source (lookup-package w (string (first args)))))
                      (loop for item in (rest args) for name = (string item) collect
                        (multiple-value-bind (symbol status) (find-symbol name source)
                          (unless (and status (or (not (eq source (find-package :keyword)))
                                                  (gethash name (world-keywords w))))
                            (cerror "Intern the missing symbol in the source package."
                                    (%with-report (make-condition 'package-error :package source)
                                      (format nil "DEFPACKAGE cannot import ~A from ~A: no such symbol"
                                              name (package-name source))))
                            (setf symbol (target-intern w name source)))
                          symbol))))))
           (let* ((doc (assoc :documentation options))
                  (name (string (second form)))
                  (nicknames (names :nicknames))
                  (locals (local-nickname-bindings w name (registered-package w name) nicknames options)))
             (let ((pkg (define-package w name :redefine t :use (names :use)
                           :shadowing-imports (imports :shadowing-import-from)
                           :imports (imports :import-from) :interns (names :intern)
                           :shadows (names :shadow) :exports (names :export) :nicknames nicknames)))
               (install-local-nicknames w pkg locals)
               (when doc (store-target-documentation w pkg t (second doc)))))))
       (when loadp (record-action s form)))
      ((eq op (standard-name s "IN-PACKAGE"))
       (select-package w (string (second form)))
       ;; The native expander's INTERN and the reader must agree.
       ;; COMPILE-FILE and LOAD dynamically bind the caller's package.
       (when (world-resident w) (setf *package* (world-current w)))
       (when loadp (record-action s form)))
      ((eq op (standard-name s "DEFTYPE"))
       (check-new-type-name s (second form))
       (install-definition s form mode loadp)
       (register-runtime-type s form mode loadp))
      ((member op (mapcar (lambda (name) (standard-name s name))
                          '("DEFUN" "DEFMACRO" "DEFCONSTANT" "DEFINE-COMPILER-MACRO"
                            "DEFINE-MODIFY-MACRO")))
       (install-definition s form mode loadp))
      (t
       (when mode
         (let ((fn (compile-helper s nil (list form) env)))
           (unless loadp (return-from process-top-level-form (funcall fn)))
           (funcall fn)))
       (when loadp
         (unless (session-load-initializer s)
           (error "No load initializer for ~S" form))
         (record-action s (funcall (session-load-initializer s) form
                                   (1+ (length (session-actions s))))))))))

(defun report-source-form (form)
  ;; Avoid printing arbitrary literals, including circular reader data.
  (cond ((and (consp form) (symbolp (car form)))
         (let ((op (symbol-name (car form))))
           (if (and (consp (cdr form)) (symbolp (second form)))
               (format t "~&; processing (~A ~A ...)~%" op (symbol-name (second form)))
               (format t "~&; processing (~A ...)~%" op))))
        (t (format t "~&; processing ...~%")))
  (finish-output))

(defun process-source (s stream &optional print-forms)
  ;; Bind *FORM-START* for the read alone: code run by a form may READ
  ;; from streams without positions.
  (loop with end = (gensym) with start = (list nil)
        for number from 0
        for form = (progn (when *source-offsets* (clrhash *source-offsets*))
                          (let ((*form-start* start))
                            (read-target (session-world s) stream nil end)))
        until (eq form end) do
          (when print-forms (report-source-form form))
          (let ((*top-level-offset* (car start)) (*form-path* (list number)))
            (process-read-form s form)))
  s)
