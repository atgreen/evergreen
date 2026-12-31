;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defvar *resident-session* nil)
(defvar *pending-macros* nil)
(defvar *pending-batch* nil)
(defvar *linked-core* nil)
(defvar *linked-specials* nil)

(defun unpack-core-fields (name fields)
  (let ((words (aref fields 4)) (at 0) (ops nil))
    (loop while (< at (length words)) do
      (let ((n (aref words at)) (op nil))
        (incf at)
        (dotimes (i n) (push (aref words at) op) (incf at))
        (setf op (nreverse op))
        (egcl.abi::decode-operands (egcl.abi::core-contract (second op))
                                   (cddr op) (aref fields 3) nil)
        (push op ops)))
    (make-core-function
     :name name :arity (aref fields 0) :minimum (aref fields 1)
     :rest-p (aref fields 2) :homes (aref fields 3) :operations (nreverse ops)
     :types (copy-tree (aref fields 5)) :notinline (copy-list (aref fields 6))
     :trip-tests (copy-list (aref fields 7)) :recovery (copy-tree (aref fields 8))
     :stack-rest-site (and (> (length fields) 9) (aref fields 9))
     :tail-calls (and (> (length fields) 10) (copy-list (aref fields 10))))))

(defun linked-core (definition revision &optional first-op)
  ;; Definition numbers are one-based and local to the original unit.
  ;; A replacement must supply its own Core even if the name is unchanged.
  (when (and *linked-core* (= revision 1) (member (aref *linked-core* 0) '(1 2))
             (<= 1 definition (length (aref *linked-core* 1))))
    ;; Reject unrelated callees before unpacking a whole function. The
    ;; packed first operation begins with its length, ID and opcode.
    (let* ((record (aref (aref *linked-core* 1) (1- definition)))
           (words (and record (aref (cdr record) 4))))
      (unless record (return-from linked-core nil))
      (when (or (not first-op) (and (> (length words) 2) (eq first-op (aref words 2)))
                (and (eq first-op :reader-forwarder) (eql 4 (aref (cdr record) 0))
                     (eql 2 (aref (cdr record) 1)) (eql 10 (aref (cdr record) 3))))
        (unpack-core-fields (car record) (cdr record))))))

(defun publish-loaded-function (s name body)
  ;; Keep calls through previously installed helpers late-bound too.
  ;; Their fallback is FDEFINITION in the running image.
  ;; Only the private symbol is stable. Read the current helper every time.
  (let ((publish (session-publisher-key s))
        (link (gethash name (session-helper-links s))))
    (funcall (gethash publish (session-helpers s)) name body)
    (setf (gethash name (session-functions s)) :loaded)
    (remhash name (session-helpers s))
    (when link (setf (car link) nil)))
  name)

;;; Install actual SETF functions, so compound names, higher-order calls
;;; and generalized places all use the resident definition publisher.
(defun write-fdefinition (fn name)
  (check-function-lock (resident-session) name "Setting the definition of")
  (install-fdefinition fn name))

(defun install-fdefinition (fn name)
  ;; Without the package lock: TRACE may wrap standard functions.
  (unless (functionp fn) (error 'type-error :datum fn :expected-type 'function))
  (check-target-function-name (resident-session) name)
  (publish-loaded-function (resident-session) name fn)
  fn)

(defun write-symbol-function (fn name)
  (unless (symbolp name) (error 'type-error :datum name :expected-type 'symbol))
  (write-fdefinition fn name))

(defun read-macro-function (name &optional environment)
  (unless (symbolp name) (error 'type-error :datum name :expected-type 'symbol))
  (let* ((s (or *active-compile-session* (resident-session)))
         (env (and environment (checked-environment s environment))))
    (or (and env (cdr (assoc name (environment-macros env))))
        (unless (and env (member name (environment-shadowed env)))
          (or (gethash name (session-macros s))
              (intrinsic-expander s name))))))

(defun write-macro-function (fn name &optional environment)
  (when environment (error 'program-error))
  (unless (symbolp name) (error 'type-error :datum name :expected-type 'symbol))
  (unless (functionp fn) (error 'type-error :datum fn :expected-type 'function))
  (let ((s (or *active-compile-session* (resident-session))))
    (check-function-lock s name "Setting the macro function of")
    (setf (gethash name (session-macros s)) fn)))

(defun save-instance-slots (object names supplied)
  ;; Allocate without running initforms. Put the values in the second
  ;; form so that references to this object, including cycles, can be
  ;; resolved once the instance exists.
  (let* ((class (class-of object)) (name (class-name class))
         (slots (funcall (find-symbol "CLASS-SLOTS" "EGCL-MOP") class))
         (keys (if supplied names
                   (loop for slot in slots
                         when (eq :instance (funcall (find-symbol "SLOT-DEFINITION-ALLOCATION" "EGCL-MOP") slot))
                           collect (funcall (find-symbol "SLOT-DEFINITION-NAME" "EGCL-MOP") slot)))))
    (unless (and name (eq (find-class name nil) class))
      (error "Cannot save an instance of an unnamed class"))
    (values `(allocate-instance (find-class ',name))
            `(progn ,@(loop for key in keys
                           when (slot-boundp object key)
                             collect `(setf (slot-value ',object ',key) ',(slot-value object key)))))))

(defun save-object-slots (object &key (slot-names nil supplied) environment)
  (declare (ignore environment))
  (let* ((s (or *active-compile-session* (resident-session)))
         (name (type-of object))
         (layout (gethash name (session-layouts s)))
         (slots (getf layout :slots)))
    (unless layout
      (return-from save-object-slots (save-instance-slots object slot-names supplied)))
    ;; A BOA constructor can run arbitrary code. Restore the stored
    ;; values directly, including read-only and inherited slots.
    (when supplied
      (dolist (key slot-names)
        (unless (slot-exists-p object key) (error "Unknown slot ~S" key))))
    (values
     (list* '%allocate-structure name
            (loop for slot in slots for key = (getf slot :name)
                  collect (if (or (not supplied) (member key slot-names))
                              (list 'quote (slot-value object key))
                              (getf slot :init))))
     nil)))

(defun resident-session ()
  (or *resident-session*
      (let* ((s (cold-session)) (w (session-world s)))
        (setup-cold-world s)
        ;; Expose the generic itself, including to callers of FUNCTION.
        (funcall (gethash (mop-symbol s "%INSTALL-CONDITION-CONSTRUCTORS") (session-helpers s))
                 (session-condition-constructors s))
        ;; The compiler's docstring writer and the runtime generic must
        ;; see the same registry. Cold cross-compilation keeps its own.
        (let ((name (standard-name s "DOCUMENTATION")))
          (setf (world-documentation w) (egcl-prim::library-helper "%DOCUMENTATION-TABLE")
                (gethash name (session-helpers s)) #'documentation
                (gethash (library-binding s name) (session-helpers s)) #'documentation))
        (let ((name (standard-name s "COMPILE-FILE")))
          (setf (gethash name (session-helpers s)) #'compile-source
                (gethash (library-binding s name) (session-helpers s)) #'compile-source))
        (dolist (pkg (list-all-packages))
          (setf (gethash pkg (world-names w)) (package-name pkg))
          (dolist (name (cons (package-name pkg) (package-nicknames pkg)))
            (setf (gethash name (world-packages w)) pkg)))
        (dolist (name *linked-specials*) (declare-target-special s name))
        (let ((cl (world-cl-package w)))
          (egcl-prim::library-helper "%INSTALL-MACRO-QUERY"
            (lambda (name &optional expander symbol-macro-p)
              ;; COMPILE-FILE owns a private macro table until LOAD.
              (let* ((session (or *active-compile-session* s))
                     (macros (session-macros session)))
                (cond (symbol-macro-p (install-symbol-macro session name expander))
                      (expander (setf (gethash name macros) expander))
                      (t (or (gethash name macros) (intrinsic-macro-p name cl))))))))
        (setf (session-publisher-key s) (private-helper-symbol w "%PUBLISH-FUNCTION")
              (session-function-publisher s) #'publish-loaded-function
              (world-resident w) t
              (world-feature-reader w) (lambda () *features*)
              *resident-session* s)
        (setf (gethash (standard-name s "MAKE-LOAD-FORM-SAVING-SLOTS") (session-helpers s))
              #'save-object-slots)
        (let ((macro (standard-name s "MACRO-FUNCTION")))
          (setf (gethash macro (session-helpers s)) #'read-macro-function
                (gethash (list 'setf macro) (session-helpers s)) #'write-macro-function))
        (setf (gethash '(setf fdefinition) (session-helpers s)) #'write-fdefinition
              (gethash '(setf symbol-function) (session-helpers s)) #'write-symbol-function)
        ;; Standard functions the resident compiler implements itself
        ;; still need function cells, for FBOUNDP and FUNCALL of a symbol.
        (let ((publish (gethash (session-publisher-key s) (session-helpers s))))
          (funcall publish (standard-name s "COMPILE") #'compile-function)
          (funcall publish (standard-name s "COPY-STRUCTURE") #'copy-structure-object))
        (flet ((names (form) (list 'quote (cdr form))))
          (setf (gethash (standard-name s "TRACE") (session-macros s))
                (lambda (form env) (declare (ignore env)) (list 'trace-functions (names form)))
                (gethash (standard-name s "UNTRACE") (session-macros s))
                (lambda (form env) (declare (ignore env)) (list 'untrace-functions (names form)))
                (gethash (standard-name s "STEP") (session-macros s))
                (lambda (form env)
                  (declare (ignore env))
                  (destructuring-bind (form) (cdr form)
                    (let ((control (and (find-package "EGCL-PORTS")
                                        (find-symbol "*STEP-CONTROL*" "EGCL-PORTS"))))
                      (if control `(let ((,control (cons :step nil))) ,form)
                          (list 'let nil form)))))))
        s)))

;;; CL:TRACE and CL:UNTRACE. A traced function's cell holds a wrapper
;;; that reports each call and its values on *TRACE-OUTPUT*, indented by
;;; the depth of traced calls, as SBCL does. Rows are (NAME ORIGINAL WRAPPER).
(defvar *traced-functions* nil)
(defvar *trace-depth* 0)
(defvar *trace-reporting* nil)

(defun trace-wrapper (name original)
  (lambda (&rest args)
    ;; Calls made while writing a report, such as to a traced FORMAT,
    ;; run untraced.
    (if *trace-reporting*
        (apply original args)
        (let ((depth *trace-depth*))
          (let ((*trace-reporting* t))
            (format *trace-output* "~&~vT~D: ~S~%" (* 2 (1+ depth)) depth (cons name args))
            (finish-output *trace-output*))
          (let ((values (let ((*trace-depth* (1+ depth)))
                          (multiple-value-list (apply original args)))))
            (let ((*trace-reporting* t))
              (format *trace-output* "~&~vT~D: ~S returned~{ ~S~}~%" (* 2 (1+ depth)) depth name values)
              (finish-output *trace-output*))
            (values-list values))))))

(defun trace-functions (names)
  (if (null names)
      (mapcar #'car *traced-functions*)
      (let ((traced nil))
        (dolist (name names (nreverse traced))
          (cond ((assoc name *traced-functions* :test #'equal) (push name traced))
                ((or (not (fboundp name)) (and (symbolp name) (read-macro-function name)))
                 (warn "~S is not a function, not tracing." name))
                (t (let* ((original (fdefinition name))
                          (wrapper (trace-wrapper name original)))
                     (install-fdefinition wrapper name)
                     (push (list name original wrapper) *traced-functions*)
                     (push name traced))))))))

(defun untrace-functions (names)
  (dolist (name (or names (mapcar #'car *traced-functions*)) t)
    (let ((row (assoc name *traced-functions* :test #'equal)))
      (when row
        (setf *traced-functions* (remove row *traced-functions*))
        ;; A later redefinition replaced the wrapper: keep it.
        (when (and (fboundp name) (eq (fdefinition name) (third row)))
          (install-fdefinition (second row) name))))))

;;; CL:COPY-STRUCTURE. The runtime copies the instance's words, so the
;;; copy needs no layout from the session that defined the structure.
;;; Structures compiled into the image, such as a --preload file's, are
;;; not registered with the type system: TYPE-OF only says T of them.
(defun copy-structure-object (object)
  (or (and (or (typep object 'structure-object) (eq (type-of object) t))
           (egcl-prim::copy-instance object))
      (error 'type-error :datum object :expected-type 'structure-object)))

(defun prepare-resident-input (s)
  (dolist (definition (reverse *pending-macros*))
    (install-resident-macro s definition))
  (setf *pending-macros* nil (world-current (session-world s)) *package*))

(defun call-with-source-reader (s fn)
  ;; LOAD and COMPILE-FILE share a world, but a nested file can have
  ;; different compile-time helpers. Restore the enclosing reader on exit.
  ;; Bind them for this thread only: other threads may read source in
  ;; the same world at the same time.
  (let ((*active-compile-session* s)
        (*source-reader* (vector (session-world s) *package*
                                 (lambda (form) (funcall (compile-helper s nil (list form))))
                                 ;; Live LOAD can retain the object returned by #.
                                 ;; Only file output needs a serializable literal.
                                 (lambda (world value)
                                   (unless (or (live-literal-session-p s) (load-form-tree-p value))
                                     (literal-graph world value))))))
    (funcall fn)))

;;; COMPILE and COMPILE-FILE report conditions detected by the compiler.
;;; A source-local handler can consume a condition before it reaches us.
;;; An enclosing handler may still muffle the diagnostic after we see it.
(defun call-noting-diagnostics (fn)
  (let* ((warnings-p nil) (failure-p nil)
         (value (handler-bind
                    (((or warning error)
                      (lambda (c)
                        (setf warnings-p t)
                        (unless (typep c 'style-warning) (setf failure-p t)))))
                  (funcall fn))))
    (values warnings-p failure-p value)))

(defun call-in-compilation-unit (fn &optional implicit)
  ;; COMPILE and COMPILE-FILE are compilation units. Nested in another,
  ;; they leave its deferred warnings to it, unless it is the REPL's
  ;; IMPLICIT unit around one form (NEW-COMPILATION-UNIT).
  (let ((var (find-symbol "*COMPILATION-UNIT*" "EGCL")))
    (if (and (boundp var) (consp (symbol-value var)) (not (nth 5 (symbol-value var))))
        (funcall fn)
        (let ((unit (new-compilation-unit implicit)))
          (multiple-value-prog1 (progv (list var) (list unit) (funcall fn))
            (egcl-prim::library-helper "%FINISH-COMPILATION-UNIT" unit))))))

;;; CL:COMPILE. Every function is already native code, so compiling an
;;; existing definition only returns its name. A lambda expression is
;;; compiled in the null lexical environment. With a name, the result
;;; becomes its macro function if it names a macro, else its definition.
;;; Returns the function or name, WARNINGS-P and FAILURE-P.
(defun compile-function (name &optional (definition nil definitionp))
  (unless (or (null name) (symbolp name)
              (and (consp name) (eq (car name) 'setf) (consp (cdr name)) (symbolp (cadr name)) (null (cddr name))))
    (error 'type-error :datum name :expected-type '(or symbol (cons (eql setf) (cons symbol null)))))
  (let ((macro (and name (symbolp name) (read-macro-function name))))
    (cond (definitionp
           (multiple-value-bind (warnings-p failure-p fn)
               (if (functionp definition)
                   (values nil nil definition)
                   (call-noting-diagnostics
                    (lambda ()
                      (call-in-compilation-unit
                       (lambda () (evaluate-source (list 'function definition)))))))
             (cond ((null name) (values fn warnings-p failure-p))
                   (macro (write-macro-function fn name) (values name warnings-p failure-p))
                   (t (write-fdefinition fn name) (values name warnings-p failure-p)))))
          ((null name)
           (error 'type-error :datum name :expected-type '(and function-name (not null))))
          ((or macro (target-fboundp (resident-session) name)) (values name nil nil))
          (t (error 'undefined-function :name name)))))

(defun evaluate-source (form)
  ;; EVAL can be called inside an ASD load. Use the global lexical
  ;; environment and restore the outer source reader on return.
  ;; Definitions record the location EGCL-EXT:*SOURCE-FILE* and
  ;; *SOURCE-POSITION* give, as when Swank compiles an editor region.
  (let ((s (resident-session)))
    (call-with-eval-source
     (lambda () (call-with-source-reader s (lambda () (process-read-form s form t nil)))))))

;;; What a top-level form returns, for LOAD :PRINT: a defining form
;;; returns what the standard says its macro does (cf. EVALUATE-DEFINITION).
(defun definition-values (s form values)
  (let ((op (and (consp form) (car form))))
    (flet ((is (&rest names) (member op (mapcar (lambda (n) (standard-name s n)) names))))
      (cond ((not (consp (cdr form))) values)
            ((is "DEFUN" "DEFMACRO" "DEFVAR" "DEFPARAMETER" "DEFCONSTANT" "DEFTYPE"
                 "DEFINE-CONDITION" "DEFSETF" "DEFINE-COMPILER-MACRO" "DEFINE-MODIFY-MACRO"
                 "DEFINE-SYMBOL-MACRO" "DEFINE-SETF-EXPANDER")
             (list (second form)))
            ((is "DEFSTRUCT") (list (let ((x (second form))) (if (consp x) (car x) x))))
            ((is "DEFCLASS") (list (find-class (second form) nil)))
            ((is "DEFGENERIC") (list (fdefinition (second form))))
            ((is "DEFPACKAGE" "IN-PACKAGE") (list (find-package (second form))))
            (t values)))))

(defvar *loading-form-start* nil)

(defun load-forms (s input)
  (call-with-source-reader
   s (lambda ()
       (let ((w (session-world s)) (end (gensym)) (*loading-form-start* (list nil)))
         (when (world-resident w) (prepare-resident-input s))
         (loop for number from 0
               for form = (let ((*form-start* *loading-form-start*))
                            (setf (car *loading-form-start*) nil)
                            (when *source-offsets* (clrhash *source-offsets*))
                            (read-target w input nil end))
               for before = *package*
               until (eq form end) do
                 (let ((values (let ((*top-level-offset* (car *loading-form-start*))
                                     (*form-path* (list number)))
                                 (multiple-value-list (process-read-form s form t nil)))))
                   ;; :PRINT T (*LOAD-PRINT*) shows each top-level form's values.
                   (when *load-print*
                     (dolist (value (definition-values s form values))
                       (format t "~&; ~S~%" value))))
                 ;; A form that sets *PACKAGE* itself, not with IN-PACKAGE,
                 ;; chooses the package the next form is read in (ANSI LOAD.15A).
                 (if (eq *package* before)
                     (setf *package* (world-current w))
                     (setf (world-current w) *package*))))))
  t)

(defun load-source (source &rest keys)
  (apply #'load-in-session (resident-session) source keys))

(defun load-in-session (s source &rest keys)
  ;; Like *PACKAGE*, the compilation policy is the caller's again after
  ;; LOAD: a file's (DECLAIM (OPTIMIZE ...)) applies to that file only,
  ;; as COMPILE-FILE's does. Other proclamations remain global.
  (let ((policy (environment-policy (session-root s))))
    (unwind-protect (apply #'load-file-in-session s source keys)
      (unless (eq policy (environment-policy (session-root s)))
        (let ((root (copy-environment (session-root s))))
          (setf (environment-policy root) policy
                (session-root s) root))))))

(defun load-file-in-session (s source &key (verbose *load-verbose*) (print *load-print*)
                                      (if-does-not-exist t) (external-format :default))
  (let ((*package* *package*) (*readtable* *readtable*)
        (*load-print* print) (*load-verbose* verbose)
        (*load-pathname* nil) (*load-truename* nil)
        (*definition-file* nil))
    (when (streamp source)
      (when verbose (format t "~&; Loading ~A~%" source))
      (return-from load-file-in-session (load-forms s source)))
    (unless (source-encoding external-format)
      (error "Unsupported source encoding ~S" external-format))
    ;; CLHS LOAD and COMPILE-FILE bind these to the merged pathname.
    (setf *load-pathname* (pathname (merge-pathnames source)))
    (with-open-file (file *load-pathname* :element-type '(unsigned-byte 8)
                          :if-does-not-exist (and if-does-not-exist :error))
      (unless file (return-from load-file-in-session nil))
      (setf *load-truename* (truename *load-pathname*))
      ;; A comment line, as other implementations print it.
      (when verbose (format t "~&; Loading ~A~%" *load-truename*))
      (when (eql (read-byte file nil) 0)
        (return-from load-file-in-session (load-native-file s file)))
      (file-position file :start)
      (setf *definition-file* (namestring *load-truename*))
      (call-with-file-source (source-text file (source-encoding external-format))
                             (lambda (input) (load-forms s input))))))

(defun source-encoding (format)
  ;; :UTF-8, :LATIN-1, or NIL, as OPEN reads character files. :DEFAULT
  ;; is EGCL-EXT:*DEFAULT-EXTERNAL-FORMAT*.
  (when (eq format :default)
    (let ((default (and (find-package "EGCL-EXT")
                        (find-symbol "*DEFAULT-EXTERNAL-FORMAT*" "EGCL-EXT"))))
      (setf format (if (and default (boundp default)) (symbol-value default) :utf-8))))
  (case format
    ((:default :utf-8 :utf8) :utf-8)
    ((:latin-1 :latin1 :iso-8859-1 :iso8859-1) :latin-1)))

(defun source-text (file &optional (encoding :utf-8))
  ;; Validate the entire source before the first compile-time effect.
  ;; Only the partial scalar crosses a block boundary. Even if its last
  ;; byte starts this block, we emit at most one character per byte.
  ;; Latin-1 is one character per byte.
  (when (eq encoding :latin-1)
    (let* ((bytes (make-array (file-length file) :element-type '(unsigned-byte 8)))
           (n (read-sequence bytes file))
           (text (make-string n)))
      (dotimes (i n) (setf (char text i) (code-char (aref bytes i))))
      (return-from source-text text)))
  (let ((bytes (make-array 16384 :element-type '(unsigned-byte 8)))
        (remaining 0) (scalar 0) (minimum 0) (chunks nil) (size 0))
    (loop for count = (read-sequence bytes file) while (plusp count) do
      (let ((text (make-string count)) (used 0))
        (dotimes (i count)
          (let ((b (aref bytes i)))
            (cond ((plusp remaining)
                   (unless (<= 128 b 191) (error "Invalid UTF-8 continuation"))
                   (setf scalar (+ (* scalar 64) (- b 128)))
                   (decf remaining)
                   (when (zerop remaining)
                     (when (or (< scalar minimum) (<= 55296 scalar 57343) (> scalar 1114111))
                       (error "Invalid UTF-8 scalar"))
                     (setf (char text used) (code-char scalar))
                     (incf used)))
                  ((< b 128)
                   (setf (char text used) (code-char b))
                   (incf used))
                  ((<= 194 b 223) (setf remaining 1 scalar (- b 192) minimum 128))
                  ((<= 224 b 239) (setf remaining 2 scalar (- b 224) minimum 2048))
                  ((<= 240 b 244) (setf remaining 3 scalar (- b 240) minimum 65536))
                  (t (error "Invalid UTF-8 leading byte")))))
        (push (cons text used) chunks)
        (incf size used)))
    (when (plusp remaining) (error "Invalid UTF-8 continuation"))
    (if (and chunks (null (cdr chunks)) (= size (length (caar chunks))))
        (caar chunks)
        (let ((result (make-string size)))
          (dolist (chunk chunks)
            (decf size (cdr chunk))
            (let ((text (car chunk)))
              (dotimes (i (cdr chunk))
                (setf (char result (+ size i)) (char text i)))))
          result))))

(defun register-source-macro (definition)
  (push definition *pending-macros*))

(defun install-resident-macro (s definition)
  ;; Compile an expander only on its first use by loaded source. Replace
  ;; the thunk in the session so subsequent uses call the native body.
  ;; Compiling them all at startup would wake the T2 worker.
  (let* ((op (car definition)) (name (second definition))
         (place-p (member op (list (standard-name s "DEFSETF")
                                   (standard-name s "DEFINE-SETF-EXPANDER"))))
         (table (cond (place-p (session-place-expanders s))
                      ((eq op (standard-name s "DEFTYPE")) (session-types s))
                      ((eq op (standard-name s "DEFINE-COMPILER-MACRO")) (session-compiler-macros s))
                      (t (session-macros s)))))
    (setf (gethash name table)
          (lambda (form env)
            (if place-p
                (install-place-definition s definition nil)
                (install-definition s definition t nil))
            (funcall (gethash name table) form env)))))

(defun write-resident-value (v depth)
  ;; Retain the REPL's depth and width bounds for recursive containers.
  (cond ((packagep v) (format t "~S" (package-name v)))
        ((pathnamep v) (format t "#P~S" (namestring v)))
        ((or (symbolp v) (characterp v) (stringp v) (integerp v) (typep v 'ratio)
             (typep v 'single-float) (typep v 'double-float) (typep v 'complex))
         (format t "~S" v))
        ((bit-vector-p v) (format t "~S" v))
        ((vectorp v)
         (if (zerop depth) (write-string "#")
             (progn
               (write-string "#(")
               (dotimes (i (min 100 (length v)))
                 (when (plusp i) (write-char #\Space))
                 (write-resident-value (aref v i) (1- depth)))
               (when (> (length v) 100) (write-string " ..."))
               (write-char #\)))))
        ((consp v)
         (if (zerop depth) (write-string "#")
             (progn
               (write-char #\()
               (loop for i from 0 while (consp v) do
                 (when (plusp i) (write-char #\Space))
                 (when (= i 100) (write-string "...") (setf v nil) (return))
                 (write-resident-value (car v) (1- depth))
                 (setf v (cdr v)))
               (when v (write-string " . ") (write-resident-value v (1- depth)))
               (write-char #\)))))
        ((arrayp v) (format t "~S" v))
        ;; #<FUNCTION NAME>, with the name the definition published.
        ((and (functionp v) (not (typep v 'generic-function))) (format t "~S" v))
        (t (format t "#<~A>" (handler-case (class-name (class-of v)) (error () 'object))))))

(declaim (special * ** *** + ++ +++ - / // ///))
(defun resident-eval (s form)
  (setf - form)
  ;; Each REPL form is a compilation unit, so its diagnostics, such as a
  ;; call to an undefined function, are reported when it is entered.
  (let ((results (multiple-value-list
                  (call-in-compilation-unit (lambda () (process-read-form s form t nil)) t))))
    (when (consp form)
      (case (car form)
        ((defun defmacro deftype defparameter defvar defconstant) (setf results (list (second form))))
        (in-package (setf *package* (world-current (session-world s))
                          results (list *package*)))))
    (setf *** ** ** * * (first results)
          +++ ++ ++ + + form
          /// // // / / results)
    results))

(defun print-resident-results (results)
  (dolist (v results) (write-resident-value v 8) (terpri)))

;;; The text the REPL prints for an unhandled condition.
(defun condition-text (c reporter)
  (or (handler-case (funcall (egcl-prim::library-helper "%REPORT") c)
        (error () nil))
      (and reporter (ignore-errors (funcall reporter c)))
      (ignore-errors (symbol-name (class-name (class-of c))))
      "Evaluation failed"))

;;; SBCL's startup options, read from the raw command line. Return
;;; NOINFORM, the two init files and the ordered batch inputs.
(defun startup-options ()
  (let ((args (cdr (egcl-ext:raw-command-line-arguments)))
        (noinform nil) (sysinit :default) (userinit :default) (inputs nil))
    (loop while args do
      (let ((arg (pop args)))
        (cond ((equal arg "--") (return))
              ((equal arg "--no-init") (setf sysinit nil userinit nil))
              ((or (equal arg "--eval") (equal arg "-e"))
               (push (cons :eval (pop args)) inputs))
              ((equal arg "--load") (push (cons :load (pop args)) inputs))
              ((equal arg "--noinform") (setf noinform t))
              ((equal arg "--no-sysinit") (setf sysinit nil))
              ((equal arg "--no-userinit") (setf userinit nil))
              ((equal arg "--sysinit") (setf sysinit (pop args)))
              ((equal arg "--userinit") (setf userinit (pop args))))))
    (values noinform sysinit userinit (nreverse inputs))))

(defun repl-banner ()
  (format t "Evergreen Common Lisp ~A (~A, ~A)~%"
          (lisp-implementation-version) (string-downcase (machine-type)) (software-type))
  (write-line "Copyright (C) 2026 Anthony Green.")
  (write-line "Licensed under the GNU GPL version 3 or later, with the Classpath Exception. No warranty.")
  (terpri)
  (write-line "Type :quit or press Ctrl-D to exit.")
  (terpri)
  (finish-output))

;;; Load an init file as SBCL loads ~/.sbclrc: with LOAD, so *PACKAGE*
;;; and the load variables are rebound. A missing default file is
;;; normal. Unlike SBCL there is no debugger, so a failure is reported
;;; and the REPL still starts.
(defun load-init-file (file explicit reporter)
  (when (or explicit (probe-file file))
    (handler-case (load-source file)
      (error (c)
        (format *error-output* "; error loading init file ~A~%" file)
        (write-line (condition-text c reporter) *error-output*)))))

(defun load-init-files (reporter)
  (multiple-value-bind (noinform sysinit userinit) (startup-options)
    (declare (ignore noinform))
    ;; On Windows /etc would refer to the current drive, which can change
    ;; with the launch directory. Only load a named system file there.
    (when (and sysinit #+windows (not (eq sysinit :default)))
      (load-init-file (if (eq sysinit :default) "/etc/egclrc" sysinit)
                      (not (eq sysinit :default)) reporter))
    (when userinit
      (let ((file (if (eq userinit :default)
                      (let ((home (user-homedir-pathname)))
                        (and home (merge-pathnames ".egclrc" home)))
                      userinit)))
        (when file (load-init-file file (not (eq userinit :default)) reporter))))))

(defun call-debugger-hooks (condition)
  ;; As in SBCL, an error no handler takes reaches
  ;; EGCL-EXT:*INVOKE-DEBUGGER-HOOK*, bound to NIL while it runs. Swank's
  ;; hook transfers control; one that returns leaves the error to the
  ;; REPL's report. The REPL still catches ERROR before *DEBUGGER-HOOK*.
  (let* ((variable 'egcl-ext:*invoke-debugger-hook*)
         (hook (and (boundp variable) (symbol-value variable))))
    (when hook
      (progv (list variable) (list nil)
        (funcall hook condition hook)))))

(defun load-error-location ()
  ;; The reader records the form's first character before parsing it.
  ;; This also locates a form that never finished reading.
  (let ((offset (car *loading-form-start*)))
    (when (and *definition-file* offset *debug-source* (<= 0 offset (length *debug-source*)))
      (format nil "~A:~D:~D: " *definition-file*
              (1+ (count #\Newline *debug-source* :end offset))
              (- offset (or (position #\Newline *debug-source* :end offset :from-end t) -1))))))

(defun resident-batch (s inputs reporter)
  ;; Capture the innermost file before unwinding restores the caller's
  ;; source context. Print only if the condition reaches the batch exit.
  (let ((location nil))
    (handler-case
        (handler-bind ((error (lambda (c)
                                (call-debugger-hooks c)
                                (setf location (load-error-location)))))
          (run-batch-inputs s inputs))
      (error (c)
        (when location (write-string location *error-output*))
        (write-line (condition-text c reporter) *error-output*)
        (finish-output *error-output*)
        (egcl::%exit 1)))))

(defun run-batch-inputs (s inputs)
  ;; Earlier actions may install packages and macros needed by the
  ;; next reader. Pass paths directly to LOAD, including quotes and spaces.
  (loop for (action . source) in inputs do
    (ecase action
      (:load (load-in-session s source))
      (:eval
       (with-input-from-string (in source)
         (let ((end (gensym)) (results nil))
           (loop
             (prepare-resident-input s)
             (let ((item (read-target (session-world s) in nil end)))
               (when (eq item end) (return))
               (setf results (resident-eval s item))))
           (when results (fresh-line) (print-resident-results results))))))))

(defun repl-paint (style text)
  ;; Colour, when the bundle's EGCL-EXT::%REPL-PAINT exists and allows it.
  (let ((paint (find-symbol "%REPL-PAINT" "EGCL-EXT")))
    (if (and paint (fboundp paint)) (funcall paint style text) text)))

;; Every compiler step is a new invocation. Resolve the private package
;; helper during bootstrap so separately saved frontends can also use it.
(defun enter-compiler-step ()
  (egcl-prim::library-helper "%INSTALL-ARITY-SIGNALLER"))

(defun resident-repl (interactive reporter step)
  (enter-compiler-step)
  ;; WebAssembly has no second thread to compile on. The runtime calls
  ;; this when T1 code gets hot.
  (when (and (eq egcl.abi::*target-architecture* :wasm64)
             (not (equal (egcl-ext:getenv "EGCL_AUTO_T2") "off")))
    (setf *eager-t2* (equal (egcl-ext:getenv "EGCL_AUTO_T2") "eager"))
    (egcl-prim:install-code nil (symbol-function 'promote-wasm64)))
  (let* ((s (resident-session)) (w (session-world s))
         (*active-compile-session* s) (end (gensym)) (pending nil) (discard-depth nil))
    (when (and (eql step 2) *pending-batch*)
      (let ((inputs *pending-batch*))
        (setf *pending-batch* nil)
        (resident-batch s inputs reporter))
      (return-from resident-repl nil))
    (unless (eql step 2)
      ;; Select once, before init files can change the environment. The
      ;; ordinary stepped REPL may carry a sparse saved Core archive.
      (let ((mode (egcl-ext:getenv "EGCL_AUTO_T2")))
        (setf *sample-helper-operands*
              (and (eql step 1)
                   (or (and (null mode) (or (null *linked-core*) (= (aref *linked-core* 0) 2)))
                       (equal mode "background") (equal mode "adaptive")))))
      (setf * nil ** nil *** nil + nil ++ nil +++ nil - nil / nil // nil /// nil
            (session-root s) (apply-declarations (session-root s)
                                                 '((special * ** *** + ++ +++ - / // ///))))
      ;; As SBCL does: the banner, then sysinit and userinit, then input.
      ;; Piped input stays quiet, like the prompts.
      (let ((inputs (nth-value 3 (startup-options))))
        (when inputs
          ;; Yield at the same boundary as the first REPL input so the
          ;; owner can enable live promotion after the init hooks finish.
          (when (and (eql step 1) (not (egcl-prim::library-helper "%LIVE-TEAM-P")))
            (setf *pending-batch* inputs)
            (return-from resident-repl 1))
          (resident-batch s inputs reporter)
          (return-from resident-repl nil)))
      (when (and interactive (not (startup-options))) (repl-banner))
      (load-init-files reporter)
      ;; Return once after setup, before the first input. A team started
      ;; by an init hook must stay live until the normal quiescent boundary.
      (when (and (eql step 1) (not (egcl-prim::library-helper "%LIVE-TEAM-P")))
        (return-from resident-repl 1)))
    (loop
      ;; The rest of an entry that was pasted, or sent whole by an editor,
      ;; is already waiting. Asking for each of its lines would be noise.
      (when (and interactive (not (and pending (listen *standard-input*))))
        (write-string (if pending (repl-paint :dim "... ")
                          (repl-paint :prompt
                                      (concatenate 'string
                                        (reduce (lambda (a b) (if (< (length b) (length a)) b a))
                                                (package-nicknames *package*) :initial-value (package-name *package*))
                                        "> "))) *error-output*)
        (finish-output *error-output*))
      (let ((line (read-line *standard-input* nil)))
        (unless line
          (when (and pending (not discard-depth)) (write-line "Incomplete input" *error-output*))
          (return))
        (setf pending (concatenate 'string (or pending "") line (string #\Newline)))
        (handler-case
            (with-input-from-string (in pending)
              (loop
                (prepare-resident-input s)
                (let ((start (file-position in)))
                  (multiple-value-bind (kind item condition) (read-repl-item w in end discard-depth)
                    (cond ((null kind) (setf pending (subseq pending start)) (return))
                          ((eq kind :discard)
                           (setf discard-depth item)
                           (when condition
                             (write-line (repl-paint :error (condition-text condition reporter)) *error-output*)))
                          ((eq item end) (setf pending nil) (return))
                          ((eq item :quit) (return-from resident-repl nil))
                          (t (let ((debugger (and interactive (find-package "EGCL-PORTS")
                                                  (find-symbol "CALL-WITH-TERMINAL-DEBUGGER" "EGCL-PORTS"))))
                               (print-resident-results
                                (if (and debugger (fboundp debugger))
                                    (funcall debugger (lambda () (resident-eval s item)) #'call-debugger-hooks)
                                    (handler-bind ((error #'call-debugger-hooks))
                                      (resident-eval s item)))))))))))
          (error (c)
            (setf pending nil discard-depth nil)
            (write-line (repl-paint :error (condition-text c reporter)) *error-output*)))
        ;; Never split a reader operation or discard a partially read form.
        ;; Returning to the owner closes the scoped worker stacks.
        ;; Defer promotion until there are no live workers to cancel.
        (when (and step (not pending) (not (egcl-prim::library-helper "%LIVE-TEAM-P")))
          (return 1))))))
