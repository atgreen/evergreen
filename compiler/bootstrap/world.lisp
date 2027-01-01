;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SBCL-hosted bootstrap world. No host package is searched for user names.
(defpackage #:egcl.xc
  (:use #:cl)
  (:export #:make-world #:read-target #:select-package #:define-package
           #:target-symbol #:world-features #:world-evaluator))
(in-package #:egcl.xc)

(defstruct (world (:constructor %world))
  resident (private-package-index 0)
  ;; These package identities are fixed for the life of the world.
  ;; The host world has a private CL package, unlike the resident world.
  cl-package keyword-package
  (packages (make-hash-table :test #'equal))
  (names (make-hash-table))
  (locals (make-hash-table :test #'eq))
  (symbols (make-hash-table))
  (plists (make-hash-table :test #'eq))
  (documentation (make-hash-table :test #'equal))
  (features '(:egcl :common-lisp :package-local-nicknames :ansi-cl))
  %evaluator %literal-validator feature-reader %current number-package vector-package hash-package sequence-package condition-package condition-plans stream-package input-package
  pathname-reader
  (pathname-literals (make-hash-table :test #'eq))
  reader-package package-library (keywords (make-hash-table :test #'equal))
  mop-package class-plans generics (method-count 0) (replacement-count 0)
  macro-lookup terminator-lookup symbol-error recursive-reader)

;;; LOAD, COMPILE-FILE and EVAL read with the caller's current package,
;;; #. evaluator and literal validator. Several threads may read source
;;; in one world at once, so a source reader binds these per thread here
;;; instead of setting the shared slots: #(world current evaluator validator).
(defvar *source-reader* nil)

;;; READ and READ-FROM-STRING in the resident world. Bind this thread's
;;; reader state rather than setting the shared world: the current package
;;; is *PACKAGE*, and #. evaluates (when *READ-EVAL* is true) with the
;;; enclosing LOAD's evaluator, or else EVAL, accepting any object.
(defun call-reading (w fn)
  (let* ((outer *source-reader*)
         (inside (and outer (eq (svref outer 0) w)))
         (*source-reader*
           (vector w *package*
                   (if inside (svref outer 2) (lambda (form) (funcall 'eval form)))
                   ;; READ itself accepts any object, even inside a LOAD whose
                   ;; source is checked for compilable literals (#807).
                   (lambda (world value) (declare (ignore world)) value))))
    (funcall fn)))

;;; The resident compiler's session tables, code buffers and installation
;;; are shared by every thread. Like SBCL's world lock, this serializes
;;; compiling and installing native code, but not running it: a compiled
;;; form that waits for other threads to compile does not hold it. The
;;; SBCL-hosted bootstrap runs in one thread.
#+egcl
(defvar *world-lock* (egcl-thread:make-mutex :name "world lock" :recursive t))

;; Expanded in the cold seed world, which has CONS but not yet APPEND or
;; LIST*, so build the form with CONS alone.
(defmacro with-world-lock (&body body)
  #+egcl (cons 'egcl-thread:with-mutex (cons (cons '*world-lock* nil) body))
  #-egcl (cons 'progn body))

(macrolet ((per-thread (name slot index)
             `(progn
                (defun ,name (w)
                  (let ((r *source-reader*))
                    (if (and r (eq (svref r 0) w)) (svref r ,index) (,slot w))))
                (defun (setf ,name) (value w)
                  (let ((r *source-reader*))
                    (if (and r (eq (svref r 0) w))
                        (setf (svref r ,index) value)
                        (setf (,slot w) value)))))))
  (per-thread world-current world-%current 1)
  (per-thread world-evaluator world-%evaluator 2)
  (per-thread world-literal-validator world-%literal-validator 3))

;;; The literal cell of a pathname: as read with #P, or any other
;;; pathname, such as one #. computed, by its namestring.
(defun pathname-literal (world x)
  (or (gethash x (world-pathname-literals world))
      (when (pathnamep x)
        (setf (gethash x (world-pathname-literals world)) (list (namestring x))))))

(defun read-physical-path (world text)
  (let* ((reader (world-pathname-reader world))
         (path (if reader (funcall reader text) (pathname text))))
    (setf (gethash path (world-pathname-literals world)) (list text))
    path))

;;; The host reads with standard syntax only. A resident world installs
;;; the library's readtable lookups, which answer user macro characters.
(defun reader-macro (world char &optional sub)
  (let ((lookup (world-macro-lookup world)))
    (and lookup (funcall lookup char sub))))

(defun reader-terminator-p (world char)
  (let ((lookup (world-terminator-lookup world)))
    (and lookup (funcall lookup char))))

(defun registered-package (world name)
  (or (gethash name (world-packages world))
      ;; Compiled libraries such as UIOP can create packages directly
      ;; in the running image, outside the compiler's package helpers.
      #+egcl
      (when (world-resident world)
        (let ((pkg (egcl-prim::library-helper "%GLOBAL-PACKAGE" name)))
          (when pkg
            (let ((canonical (package-name pkg)))
              (setf (gethash pkg (world-names world)) canonical)
              (dolist (alias (cons canonical (package-nicknames pkg)))
                (setf (gethash alias (world-packages world)) pkg)))
            pkg)))))

(defun %with-report (condition text)
  (declare (ignorable text))
  #+egcl (funcall (egcl-prim::library-helper "%WITH-REPORT") condition text)
  #-egcl condition)

(defun lookup-package (world name)
  (or (registered-package world name)
      (if (world-resident world)
          (error (%with-report (make-condition 'package-error :package name)
                               (format nil "Package ~A does not exist" name)))
          (error "No target package ~S" name))))

;;; Compiler and FASL references contain global names. Only a source
;;; designator consults the owner. Never cache that answer globally.
(defun local-package (w owner name)
  #+egcl
  (when (world-resident w)
    (return-from local-package (egcl-prim::library-helper "%LOCAL-PACKAGE" name owner)))
  (cdr (assoc name (gethash owner (world-locals w)) :test #'equal)))

(defun source-package (w name)
  (or (local-package w (if (world-resident w) *package* (world-current w)) name)
      (registered-package w name)))

(defun local-nickname-bindings (w name pkg nicknames options)
  ;; Check every option before creating the owner or modifying its aliases.
  (let ((bindings nil))
    (dolist (option options)
      (when (eq (car option) :local-nicknames)
        (dolist (pair (cdr option))
          (let* ((key (string (first pair)))
                 (target (lookup-package w (string (second pair))))
                 (old (or (cdr (assoc key bindings :test #'equal))
                          (and pkg (local-package w pkg key)))))
            (when (or (and old (not (eq old target)))
                      (member key '("CL" "COMMON-LISP" "KEYWORD") :test #'equal)
                      (equal key name) (member key nicknames :test #'equal)
                      (and pkg (eq pkg (registered-package w key))))
              (error 'package-error :package (or pkg name)))
            (unless old (push (cons (copy-seq key) target) bindings))))))
    (nreverse bindings)))

(defun install-local-nicknames (w pkg bindings)
  (dolist (binding bindings)
    #+egcl
    (when (world-resident w)
      (egcl-ext:add-package-local-nickname (car binding) (cdr binding) pkg))
    (unless (world-resident w)
      (push binding (gethash pkg (world-locals w))))))

(defun select-package (world name)
  (setf (world-current world) (lookup-package world name)))

(defun make-private-package (world)
  ;; A session may rebind *GENSYM-COUNTER*. Other worlds can still
  ;; own physical packages in the same host registry.
  (loop for name = (format nil "EGCL.XC.~D" (incf (world-private-package-index world)))
        unless (find-package name) return (make-package name :use nil)))

(defun define-package (world name &key redefine nicknames use exports shadows shadowing-imports imports interns)
  ;; COMPILE-FILE can encounter DEFPACKAGE again in the same world.
  ;; Keep existing symbols (and their bindings) and replay the options.
  (let* ((registry (world-packages world))
         (existing (and redefine (gethash name registry)))
         (packages (mapcar (lambda (n) (lookup-package world n)) use)))
    (when (and existing (not (equal name (gethash existing (world-names world)))))
      (error 'package-error :package name))
    (dolist (alias (cons name nicknames))
      (let ((owner (gethash alias registry)))
        (when (and owner (not (eq owner existing)))
          (error 'package-error :package alias))))
    (let ((pkg (or existing
                   (if (world-resident world) (make-package name :nicknames nicknames :use nil)
                       (make-private-package world)))))
      (when (and existing (world-resident world) nicknames)
        (let ((old (package-nicknames pkg)))
          (unless (subsetp nicknames old :test #'equal)
            (rename-package pkg name (union old nicknames :test #'equal)))))
      ;; Resolve conflicts before importing any inherited names. SHADOW
      ;; must create local symbols even for the names T and NIL.
      ;; Legacy EGCL hosts reject an empty designator list.
      (when shadows (shadow shadows pkg))
      (when shadowing-imports (shadowing-import shadowing-imports pkg))
      (when packages (use-package packages pkg))
      (when imports (import imports pkg))
      (dolist (s interns) (intern s pkg))
      ;; A list: (EXPORT NIL) would export no symbols, not CL:NIL, which
      ;; closer-mop's C2CL re-exports.
      (dolist (s exports) (export (list (intern s pkg)) pkg))
      (setf (gethash pkg (world-names world)) name)
      (dolist (alias (cons name nicknames))
        (setf (gethash alias (world-packages world)) pkg))
      pkg)))

;;; A resident world signals the library's READER-ERROR, which is also a
;;; PACKAGE-ERROR. NAME is NIL when the package itself is missing.
(defun symbol-error (world package name)
  (let ((make (world-symbol-error world)))
    (cond (make (error (funcall make package name)))
          (name (error "Unavailable target symbol ~A:~A" package name))
          (t (error "No target package ~S" package)))))

(defun world-locks-ignored-p (world)
  ;; EGCL-EXT:*IGNORE-PACKAGE-LOCKS* in a running image. Found directly,
  ;; since TARGET-SYMBOL itself asks.
  #-egcl (declare (ignore world))
  #+egcl (and (world-resident world)
              (let ((flag (find-symbol "*IGNORE-PACKAGE-LOCKS*" "EGCL-EXT")))
                (and flag (boundp flag) (symbol-value flag) t))))

(defun target-symbol (world package name &optional internal local)
  (let ((pkg (if package
                 ;; Includes packages a compiled library such as UIOP made
                 ;; directly in the running image (UIOP:DEFINE-PACKAGE).
                 (or (if local (source-package world package) (registered-package world package))
                     (symbol-error world package nil))
                 (world-current world))))
    ;; A literal requests the symbol itself, including inherited NIL.
    ;; INTERN performs the accessibility search and installs a new name
    ;; on a miss. Avoid a second search through the entire use list.
    ;; Keep the CL restriction and the world's KEYWORD registration below.
    (when (and (eq internal :literal)
               (not (eq pkg (world-cl-package world)))
               (not (eq pkg (world-keyword-package world))))
      (return-from target-symbol (values (intern name pkg))))
    (multiple-value-bind (symbol status) (find-symbol name pkg)
      ;; INTERN repeats FIND-SYMBOL for an accessible name. Even on a
      ;; hit, register keywords in this world and enforce package access.
      (cond ((eq pkg (world-keyword-package world))
             (setf (gethash name (world-keywords world))
                   (if status symbol (intern name pkg))))
            ((eq status :external) symbol)
            ;; CL:: finds the few symbols present in CL, never interns one,
            ;; except inside WITHOUT-PACKAGE-LOCKS.
            ((and internal status (eq pkg (world-cl-package world))) (values symbol status))
            ((and internal (eq pkg (world-cl-package world)) (world-locks-ignored-p world))
             (intern name pkg))
            ((and (or internal (null package))
                  (not (eq pkg (world-cl-package world))))
             (if status (values symbol status) (intern name pkg)))
            (t (symbol-error world (if (world-symbol-error world) pkg (gethash pkg (world-names world)))
                             name))))))

(defparameter *composed-accessors*
  '(caar cadr cdar cddr
    caaar caadr cadar caddr cdaar cdadr cddar cdddr
    caaaar caaadr caadar caaddr cadaar cadadr caddar cadddr
    cdaaar cdaadr cdadar cdaddr cddaar cddadr cdddar cddddr))

(defparameter *file-defaults*
  '(("*COMPILE-FILE-PATHNAME*" nil) ("*COMPILE-FILE-TRUENAME*" nil)
    ("*LOAD-PATHNAME*" nil) ("*LOAD-TRUENAME*" nil)
    ("*COMPILE-PRINT*" nil) ("*COMPILE-VERBOSE*" t)
    ("*LOAD-PRINT*" nil) ("*LOAD-VERBOSE*" nil) ("*MODULES*" nil)))

;; Defaults from Evergreen lib/boot.lisp WITH-STANDARD-IO-SYNTAX.
;; READTABLE, PACKAGE and dispatch tables need per-image objects.
(defparameter *io-defaults*
  '(("*PRINT-ARRAY*" t) ("*PRINT-BASE*" 10) ("*PRINT-CASE*" :upcase)
    ("*PRINT-CIRCLE*" nil) ("*PRINT-ESCAPE*" t) ("*PRINT-GENSYM*" t)
    ("*PRINT-LENGTH*" nil) ("*PRINT-LEVEL*" nil) ("*PRINT-LINES*" nil)
    ("*PRINT-MISER-WIDTH*" nil) ("*PRINT-PRETTY*" nil) ("*PRINT-RADIX*" nil)
    ("*PRINT-READABLY*" t) ("*PRINT-RIGHT-MARGIN*" nil)
    ("*READ-BASE*" 10) ("*READ-EVAL*" t) ("*READ-SUPPRESS*" nil)))

;; WITH-STANDARD-IO-SYNTAX binds only the I/O subset.
(defparameter *initial-special-defaults*
  (append *io-defaults* *file-defaults* '(("*DEBUGGER-HOOK*" nil) ("*BREAK-ON-SIGNALS*" nil))))

;;; The EGCL-MOP functions the MOP library implements, each as %NAME.
;;; EGCL-MOP's other names, such as its generic functions, are ordinary
;;; definitions made when the image is built.
(defparameter *mop-library-functions*
  '("EXPAND-TYPE" "DEFINE-LOAD-FORM-OBJECT" "LOAD-FORM-OBJECT" "STRUCTURE-PARTS" "READ-STRUCTURE" "SET-GENERIC-FUNCTION-CLASS" "STANDARD-COMPUTE-SLOTS" "STANDARD-EFFECTIVE-SLOT"
    "STANDARD-COMPUTE-DEFAULT-INITARGS" "SET-CLASS-NAME" "STANDARD-SLOT-VALUE" "STANDARD-WRITE-SLOT" "STANDARD-SLOT-BOUNDP"
    "STANDARD-SLOT-MAKUNBOUND" "CLASS-DIRECT-SUPERCLASSES" "CLASS-DIRECT-SUBCLASSES" "CLASS-PRECEDENCE-LIST"
    "CLASS-DIRECT-SLOTS" "CLASS-SLOTS" "STANDARD-CLASS-DIRECT-DEFAULT-INITARGS" "STANDARD-CLASS-DEFAULT-INITARGS"
    "CLASS-FINALIZED-P" "FINALIZE-INHERITANCE" "STANDARD-CLASS-PROTOTYPE" "SLOT-DEFINITION-NAME"
    "SLOT-DEFINITION-INITARGS" "SLOT-DEFINITION-INITFORM" "STANDARD-SLOT-DEFINITION-INITFUNCTION"
    "SLOT-DEFINITION-TYPE" "SLOT-DEFINITION-ALLOCATION" "SLOT-DEFINITION-READERS"
    "SLOT-DEFINITION-WRITERS" "STANDARD-SLOT-DEFINITION-LOCATION" "INTERN-EQL-SPECIALIZER"
    "EQL-SPECIALIZER-OBJECT" "GENERIC-FUNCTION-METHODS" "GENERIC-FUNCTION-NAME"
    "GENERIC-FUNCTION-LAMBDA-LIST" "GENERIC-FUNCTION-ARGUMENT-PRECEDENCE-ORDER"
    "GENERIC-FUNCTION-METHOD-CLASS" "METHOD-SPECIALIZERS" "METHOD-GENERIC-FUNCTION"
    "FIND-METHOD-COMBINATION" "GENERIC-FUNCTION-DECLARATIONS" "GENERIC-FUNCTION-METHOD-COMBINATION"
    "METHOD-FUNCTION" "METHOD-LAMBDA-LIST"
    "SPECIALIZER-DIRECT-METHODS" "SPECIALIZER-DIRECT-GENERIC-FUNCTIONS"
    "COMPUTE-APPLICABLE-METHODS-USING-CLASSES" "STANDARD-COMPUTE-CLASS-PRECEDENCE-LIST" "ENSURE-CLASS"))

;;; Standard functions implemented as %NAME in a private library unit.
;;; One row per library: (KEY [MARKER] ENTRY ...). The table drives the
;;; CL export, LIBRARY-BINDING routing and the host's compile-time
;;; helper for each name. Rows marked :DESIGNATORS take function
;;; designators, which their helpers translate like MEMBER-IF's.
(defparameter *library-functions*
  '((:mop "ENSURE-GENERIC-FUNCTION")
    (:sequence "RPLACA" "RPLACD" "REVAPPEND" "TAILP" "NBUTLAST" "COPY-ALIST" "CHARACTER"
     "GET-PROPERTIES" "FILL"
     "CHAR-INT" "UPPER-CASE-P" "LOWER-CASE-P" "BOTH-CASE-P" "ALPHA-CHAR-P" "ALPHANUMERICP"
     "GRAPHIC-CHAR-P" "STANDARD-CHAR-P" "DIGIT-CHAR" "CHAR-NAME" "NAME-CHAR"
     "CHAR/=" "CHAR<" "CHAR>" "CHAR<=" "CHAR>=" "CHAR-EQUAL" "CHAR-NOT-EQUAL"
     "CHAR-LESSP" "CHAR-GREATERP" "CHAR-NOT-GREATERP" "CHAR-NOT-LESSP"
     "STRING/=" "STRING<=" "STRING>" "STRING>=" "STRING-NOT-EQUAL" "STRING-LESSP"
     "STRING-GREATERP" "STRING-NOT-GREATERP" "STRING-NOT-LESSP"
     "STRING-CAPITALIZE" "NSTRING-UPCASE" "NSTRING-DOWNCASE" "NSTRING-CAPITALIZE")
    (:sequence :designators "MAPCAN" "MAPCON" "MAPL" "MAPLIST"
     "ASSOC-IF" "ASSOC-IF-NOT" "RASSOC" "RASSOC-IF" "RASSOC-IF-NOT" "MEMBER-IF-NOT"
     "SUBST" "SUBST-IF" "SUBST-IF-NOT" "NSUBST" "NSUBST-IF" "NSUBST-IF-NOT"
     "SUBLIS" "NSUBLIS" "TREE-EQUAL" "UNION" "NUNION" "SUBSETP"
     "NINTERSECTION" "NSET-DIFFERENCE" "NSET-EXCLUSIVE-OR"
     "FIND-IF-NOT" "POSITION-IF-NOT" "COUNT-IF-NOT" "DELETE" "DELETE-IF" "DELETE-IF-NOT"
     "COMPLEMENT" "NOTANY" "NOTEVERY" "NSUBSTITUTE" "NSUBSTITUTE-IF" "NSUBSTITUTE-IF-NOT"
     "MISMATCH" "MERGE")
    (:number "NUMBERP" "REALP" "RATIONALP" "FLOATP" "TRUNCATE" "REM" "FLOOR" "ROUND"
     "SIGNUM" "CONJUGATE" "RATIONALIZE" "ISQRT" "LCM" "LOGCOUNT" "LOGEQV" "LOGNAND" "LOGNOR"
     "LOGANDC1" "LOGORC1" "LOGORC2" "LOGTEST" "BYTE-SIZE" "BYTE-POSITION" "MASK-FIELD"
     "LDB-TEST" "DEPOSIT-FIELD" "DPB" "BOOLE" "FLOAT-RADIX"
     "ENCODE-UNIVERSAL-TIME" "DECODE-UNIVERSAL-TIME" "GET-UNIVERSAL-TIME" "GET-DECODED-TIME"
     "GET-INTERNAL-REAL-TIME" "GET-INTERNAL-RUN-TIME" "RANDOM-STATE-P" "MAKE-RANDOM-STATE"
     "FLOAT" "RATIONAL" "INTEGER-DECODE-FLOAT" "DECODE-FLOAT" "SCALE-FLOAT" "FLOAT-SIGN"
     "FLOAT-DIGITS" "FLOAT-PRECISION" "FFLOOR" "FCEILING" "FTRUNCATE" "FROUND"
     "SQRT" "EXP" "LOG" "SIN" "COS" "TAN" "ASIN" "ACOS" "ATAN" "SINH" "COSH" "TANH"
     "ASINH" "ACOSH" "ATANH" "CIS" "PHASE")
    (:vector "VECTORP" "ARRAY-DIMENSIONS" "FILL-POINTER" "BIT" "SBIT"
     ("VECTOR" "%VECTOR-FROM-ARGS") "MAKE-ARRAY"
     "ARRAYP" "ARRAY-RANK" "ARRAY-DIMENSION" "ARRAY-IN-BOUNDS-P" "ARRAY-ROW-MAJOR-INDEX"
     "BIT-AND" "BIT-IOR" "BIT-XOR" "BIT-EQV" "BIT-NAND" "BIT-NOR" "BIT-ANDC1" "BIT-ANDC2"
     "BIT-ORC1" "BIT-ORC2" "BIT-NOT" "ADJUST-ARRAY"
     ;; Compiled inline; these entries give them function objects.
     "ARRAY-ELEMENT-TYPE" "UPGRADED-ARRAY-ELEMENT-TYPE" "ADJUSTABLE-ARRAY-P" "ARRAY-HAS-FILL-POINTER-P"
     "VECTOR-PUSH" "VECTOR-PUSH-EXTEND" "VECTOR-POP")
    (:package "SET-MACRO-CHARACTER" "GET-MACRO-CHARACTER" "MAKE-DISPATCH-MACRO-CHARACTER"
              "SET-DISPATCH-MACRO-CHARACTER" "GET-DISPATCH-MACRO-CHARACTER" "SET-SYNTAX-FROM-CHAR"
              "LOGICAL-PATHNAME" "LOGICAL-PATHNAME-TRANSLATIONS" "LOAD-LOGICAL-PATHNAME-TRANSLATIONS")
    (:package "MERGE-PATHNAMES" "ENOUGH-NAMESTRING" "HOST-NAMESTRING" "SLEEP"
     "SPECIAL-OPERATOR-P" "COMPILED-FUNCTION-P" "GENTEMP" "FIND-ALL-SYMBOLS" "APROPOS-LIST"
     "APROPOS" "SOFTWARE-TYPE" "SOFTWARE-VERSION" "MACHINE-INSTANCE" "MACHINE-VERSION"
     "MACHINE-TYPE" "LONG-SITE-NAME" "SHORT-SITE-NAME" "FUNCTION-LAMBDA-EXPRESSION"
     "FILE-AUTHOR" "UPGRADED-COMPLEX-PART-TYPE" ("REQUIRE" "%REQUIRE-MODULE") "DISASSEMBLE"
     "MAKE-ECHO-STREAM" "ECHO-STREAM-INPUT-STREAM" "ECHO-STREAM-OUTPUT-STREAM"
     ;; Compiled inline; these entries give them function objects.
     "VALUES-LIST" "MAKE-STRING")
    (:hash "SXHASH" "HASH-TABLE-REHASH-SIZE" "HASH-TABLE-REHASH-THRESHOLD")
    (:input "UNREAD-CHAR" "LISTEN" "READ-CHAR-NO-HANG" "CLEAR-INPUT" "FILE-LENGTH"
     "STREAM-ELEMENT-TYPE" "INTERACTIVE-STREAM-P" "Y-OR-N-P" "YES-OR-NO-P"
     "FILE-STRING-LENGTH" "STREAM-EXTERNAL-FORMAT")
    (:condition "INVOKE-DEBUGGER" "CERROR" "BREAK" "UNBOUND-SLOT-INSTANCE"
     "INVALID-METHOD-ERROR" "METHOD-COMBINATION-ERROR")
    (:stream "PRIN1" "PRINT" "PPRINT" "PRIN1-TO-STRING" "PRINC-TO-STRING" "WRITE"
     "WRITE-TO-STRING" "CLEAR-OUTPUT" "DESCRIBE" "INSPECT" "ROOM" "DRIBBLE" "ED"
     "PPRINT-FILL" "PPRINT-LINEAR" "PPRINT-TABULAR" "PPRINT-NEWLINE" "PPRINT-INDENT"
     "PPRINT-TAB" "COPY-PPRINT-DISPATCH" "SET-PPRINT-DISPATCH" "PPRINT-DISPATCH")
    (:reader "READ" "READ-DELIMITED-LIST")))

;;; Standard integer constants, with SBCL's values so host helpers agree.
(defparameter *library-constants*
  '(("BOOLE-CLR" 0) ("BOOLE-SET" 1) ("BOOLE-1" 2) ("BOOLE-2" 3) ("BOOLE-C1" 4)
    ("BOOLE-C2" 5) ("BOOLE-AND" 6) ("BOOLE-IOR" 7) ("BOOLE-XOR" 8) ("BOOLE-EQV" 9)
    ("BOOLE-NAND" 10) ("BOOLE-NOR" 11) ("BOOLE-ANDC1" 12) ("BOOLE-ANDC2" 13)
    ("BOOLE-ORC1" 14) ("BOOLE-ORC2" 15)))

;;; An entry is a name, or (NAME PRIVATE-NAME) when %NAME is taken.
(defun library-entry-name (entry)
  (if (consp entry) (car entry) entry))

(defvar *library-function-index* nil)

(defun library-function-entry (op)
  ;; Index the immutable rows on first use. The host can reload the
  ;; table, and a fresh resident compiler owns a different copy.
  (unless (and *library-function-index*
               (eq (car *library-function-index*) *library-functions*))
    (let ((table (make-hash-table :test #'equal)))
      (dolist (row *library-functions*)
        (dolist (entry (cdr row))
          (unless (symbolp entry)
            (let ((name (library-entry-name entry)))
              ;; Preserve the first matching row in source order.
              (unless (gethash name table)
                (setf (gethash name table) (cons entry (car row))))))))
      (setf *library-function-index* (cons *library-functions* table))))
  (let ((hit (gethash op (cdr *library-function-index*))))
    (when hit (values (car hit) (cdr hit)))))

(defun library-private-name (op entry)
  (if (consp entry) (second entry) (concatenate 'string "%" op)))

(defun library-function-package (w key)
  (case key
    (:sequence (world-sequence-package w))
    (:number (world-number-package w))
    (:mop (world-mop-package w))
    (:stream (world-stream-package w))
    (:vector (world-vector-package w))
    (:hash (world-hash-package w))
    (:package (world-package-library w))
    (:condition (world-condition-package w))
    (:input (world-input-package w))
    (:reader (world-reader-package w))))

;;; Other names whose static calls and designators bind a library's
;;; %NAME. Unlike *LIBRARY-FUNCTIONS*, the libraries define these by
;;; hand, so the table exports nothing and generates no helper. One row
;;; per source: (SOURCE KEY ENTRY ...). SOURCE is the name of the
;;; symbol's home package, or :STANDARD for a COMMON-LISP name. KEY
;;; names the library, as in LIBRARY-FUNCTION-PACKAGE, and an ENTRY is
;;; spelled as in *LIBRARY-FUNCTIONS*. Package rows are tried first, in
;;; order; a standard name tries *LIBRARY-FUNCTIONS* before its row.
(defparameter *library-routes*
  `(("EGCL-EXT" :condition ("EXIT" "%EXIT-WITH-CODE"))
    ("EGCL" :condition ("%EXIT" "%EXIT") ("%SAVE-IMAGE" "%SAVE-IMAGE"))
    ("EGCL-FIBER" :package "LIST-ALL-FIBERS" "PRINT-FIBER-BACKTRACE"
     "FIBER-PIN" "FIBER-UNPIN" "FIBER-CAN-YIELD-P"
     "CANCEL-FIBER" "FIBER-CANCELLATION-REQUESTED-P" "CHECK-FIBER-CANCELLATION" "FIBER-SLEEP" "FIBER-PARK"
     "FIBER-ERROR-FIBER" "FIBER-ERROR-CAUSE"
     "MAKE-FIBER" "FIBER-P" "CURRENT-FIBER" "FIBER-NAME"
     "FIBER-STATE" "FIBER-ALIVE-P" "FIBER-CARRIER-THREAD" "FIBER-YIELD"
     "FIBER-JOIN" "FIBER-RESULT" "FIBER-ERROR-P" "SCHEDULER-GROUP-P"
     "SCHEDULER-GROUP-CARRIERS" "START-FIBERS" "SUBMIT-FIBER" "FINISH-FIBERS"
     "RUN-FIBERS" "FIBER-GROUP-DONE-P")
    ("EGCL-THREAD" :package "MAKE-THREAD" "JOIN-THREAD" "CURRENT-THREAD" "THREAD-NAME" "THREAD-ALIVE-P"
     "ALL-THREADS" "THREAD-YIELD" "INTERRUPT-THREAD" "PRINT-THREAD-BACKTRACE"
     "FRAME-MARK" "CAPTURE-FRAMES" "REINSTATE-FRAMES"
     "MAKE-MUTEX" "MUTEX-P" "GRAB-MUTEX" "RELEASE-MUTEX" "MAKE-CONDITION-VARIABLE"
     "CONDITION-VARIABLE-P" "CONDITION-WAIT" "CONDITION-NOTIFY" "CONDITION-BROADCAST" "THREAD-P")
    ("EGCL-FFI" :package "EMBED-FOREIGN-LIBRARY" "EMBEDDED-FOREIGN-LIBRARIES" "EMBEDDED-FOREIGN-LIBRARY-P"
     "LOAD-EMBEDDED-LIBRARY")
    ("EGCL-EXT" :package "MAP-READTABLE-MACRO-CHARACTERS" "READTABLE-BASE-CHAR-PREFERENCE")
    ("EGCL-EXT" :hash "HASH-TABLE-WEAKNESS")
    ("EGCL" :package ("%STORE-DOCUMENTATION" "%STORE-DOCUMENTATION"))
    ;; EGCL::FILE-STREAM-PATHNAME is the input library's, for PATHNAME.
    ("EGCL" :input "FILE-STREAM-PATHNAME")
    ("EGCL-MOP" :mop ,@*mop-library-functions*)
    ("EGCL-EXT" :mop "FUNCALLABLE-INSTANCE-FUNCTION" "SET-FUNCALLABLE-INSTANCE-FUNCTION"
     "GENERIC-METHOD-PROFILE" "GENERIC-RECEIVER-PROFILE" "GENERIC-RECEIVER-PROFILE-COUNT"
     "GENERIC-RECEIVER-PROFILE-DISTINCT-COUNT")
    ("EGCL-EXT" :package "SAVE-LISP-AND-DIE" "RAW-COMMAND-LINE-ARGUMENTS" "RUN-PROGRAM" "EMBED-FILE"
     "EMBEDDED-FILE-P" "EMBEDDED-FILES" "EVENTS-START" "EVENTS-STOP" "EVENTS-COUNT" "EVENTS-RESET"
     "EVENTS-REPORT" "EVENTS-JSON" "EVENTS-SUMMARY" "DUMP-THREADS" "RETAINING-PATH" "DIAGNOSTIC-REPORT"
     "FLIGHT-JSON" "WATCHDOG-KICK" "MEMORY-SNAPSHOT" "MEMORY-DIFF" "ADD-PACKAGE-LOCAL-NICKNAME"
     "REMOVE-PACKAGE-LOCAL-NICKNAME" "PACKAGE-LOCAL-NICKNAMES" "PACKAGE-LOCALLY-NICKNAMED-BY-LIST"
     "FLOAT-TRAPS" "SET-FLOAT-TRAPS" "FUNCTION-TIER" "FUNCTION-INVOKE-COUNT" "EXPLAIN-OPTIMIZATION"
     "GETENV" "SETENV" "UNSETENV" "GETCWD" "CHDIR" "DELETE-DIRECTORY" "%BUILD-FINGERPRINT" "%RAW-ENVIRONMENT")
    (:standard :reader "READ-FROM-STRING" "READ-PRESERVING-WHITESPACE")
    (:standard :vector "ARRAY-DISPLACEMENT")
    (:standard :package ("COMPILE-FILE" "%COMPILE-SOURCE") ("LOAD" "%LOAD-SOURCE")
     "MAKE-CONCATENATED-STREAM" "CONCATENATED-STREAM-STREAMS"
     "MAKE-BROADCAST-STREAM" "BROADCAST-STREAM-STREAMS"
     "OPEN-STREAM-P" "FINISH-OUTPUT"
     "FORCE-OUTPUT"
     "MAKE-TWO-WAY-STREAM" "TWO-WAY-STREAM-INPUT-STREAM"
     "TWO-WAY-STREAM-OUTPUT-STREAM" "MAKE-SYNONYM-STREAM" "SYNONYM-STREAM-SYMBOL"
     "INPUT-STREAM-P" "OUTPUT-STREAM-P"
     "STREAMP" "COPY-READTABLE" "READTABLEP" "READTABLE-CASE"
     "LISP-IMPLEMENTATION-VERSION" "PROVIDE" "TYPE-OF" "PATHNAMEP" "PATHNAME"
     "USER-HOMEDIR-PATHNAME" "TRANSLATE-LOGICAL-PATHNAME" "ENSURE-DIRECTORIES-EXIST" "DELETE-FILE" "RENAME-FILE" "TRUENAME" "PROBE-FILE" "DIRECTORY" "FILE-WRITE-DATE"
     "COMPILE-FILE-PATHNAME" "MAKE-PATHNAME" "PATHNAME-HOST" "PATHNAME-DEVICE" "PATHNAME-DIRECTORY" "PATHNAME-NAME" "PATHNAME-TYPE" "PATHNAME-VERSION" "WILD-PATHNAME-P" "PATHNAME-MATCH-P" "TRANSLATE-PATHNAME"
     "PARSE-NAMESTRING" "NAMESTRING" "DIRECTORY-NAMESTRING" "FILE-NAMESTRING"
     "MAKE-PACKAGE" "UNEXPORT" "RENAME-PACKAGE" "DELETE-PACKAGE" "PACKAGE-USE-LIST" "PACKAGE-USED-BY-LIST" "USE-PACKAGE" "UNUSE-PACKAGE"
     "LIST-ALL-PACKAGES" "FIND-PACKAGE" "PACKAGEP" "PACKAGE-NAME" "PACKAGE-NICKNAMES"
     "FIND-SYMBOL" "SYMBOL-PACKAGE" "INTERN" "MAKE-SYMBOL" "GENSYM"
     "SYMBOL-NAME" "KEYWORDP"
     "COPY-SYMBOL" "EXPORT" "IMPORT" "UNINTERN"
     "SHADOW" "SHADOWING-IMPORT" "PACKAGE-SHADOWING-SYMBOLS"
     "GET" "GETF" "REMPROP" "SYMBOL-PLIST"
     "SET" "SYMBOL-VALUE" "FDEFINITION" "FBOUNDP" "FMAKUNBOUND" "SYMBOL-FUNCTION" "BOUNDP" "MAKUNBOUND")
    (:standard :number "INTEGERP" "ABS" "GCD" "INTEGER-LENGTH" "MINUSP" "*" "/" "NUMERATOR" "DENOMINATOR"
     "BYTE" "LOGAND" "LOGIOR" "LOGXOR" "LOGANDC2" "ASH" "EXPT" "CEILING" "MAX" "MOD" "MIN" "LOGNOT"
     "LOGBITP" "LDB" "COMPLEX" "COMPLEXP" "REALPART" "IMAGPART" "RANDOM" "PARSE-INTEGER" "DIGIT-CHAR-P"
     "1+" "1-" "PLUSP" "ZEROP" "/=" "=" "<" ">" "<=" ">=")
    (:standard :mop "PRINT-OBJECT" "SLOT-UNBOUND" "NO-APPLICABLE-METHOD" "UPDATE-INSTANCE-FOR-REDEFINED-CLASS"
     "MAKE-INSTANCES-OBSOLETE" "COMPUTE-APPLICABLE-METHODS" "DESCRIBE-OBJECT" "SHARED-INITIALIZE"
     "UPDATE-INSTANCE-FOR-DIFFERENT-CLASS" "SLOT-MISSING" "NO-NEXT-METHOD" "FUNCTION-KEYWORDS"
     "MAKE-LOAD-FORM" "DOCUMENTATION" "FIND-METHOD" "REMOVE-METHOD" "ADD-METHOD" "ALLOCATE-INSTANCE"
     "METHOD-QUALIFIERS" "SUBTYPEP" "MAKE-INSTANCE" "INITIALIZE-INSTANCE" "CHANGE-CLASS"
     "REINITIALIZE-INSTANCE" "TYPEP"
     "SLOT-EXISTS-P" "SLOT-VALUE" "SLOT-BOUNDP" "SLOT-MAKUNBOUND" "FIND-CLASS" "CLASS-NAME" "CLASS-OF")
    (:standard :input "MAKE-STRING-INPUT-STREAM" "OPEN" "CLOSE" "READ-SEQUENCE" "PEEK-CHAR" "WRITE-BYTE"
     "READ-BYTE" "READ-CHAR" "READ-LINE" "FILE-POSITION")
    (:standard :stream "MAKE-STRING-OUTPUT-STREAM" "GET-OUTPUT-STREAM-STRING"
     "WRITE-STRING" "WRITE-LINE" "WRITE-SEQUENCE" "FRESH-LINE" "TERPRI" "PRINC" "WRITE-CHAR" "STRING" "FORMAT")
    (:standard :condition "PRINT-NOT-READABLE-OBJECT" "STREAM-ERROR-STREAM" "CELL-ERROR-NAME"
     "PACKAGE-ERROR-PACKAGE" "FILE-ERROR-PATHNAME"
     "RESTART-NAME" "FIND-RESTART" "COMPUTE-RESTARTS" "INVOKE-RESTART"
     "INVOKE-RESTART-INTERACTIVELY" "STORE-VALUE" "USE-VALUE"
     "CONTINUE" "ABORT" "MUFFLE-WARNING"
     "MAKE-CONDITION" "WARN" "SIGNAL" "ERROR" "TYPE-ERROR-DATUM"
     "ARITHMETIC-ERROR-OPERATION" "ARITHMETIC-ERROR-OPERANDS"
     "TYPE-ERROR-EXPECTED-TYPE" "SIMPLE-CONDITION-FORMAT-CONTROL"
     "SIMPLE-CONDITION-FORMAT-ARGUMENTS")
    ;; LIBRARY-ROUTES adds the list accessors and sequence scans.
    (:standard :sequence "REST" "NTH" "NTHCDR"
     "ENDP" "ACONS" "CONSTANTLY" "COPY-TREE" "MAKE-LIST" "PAIRLIS" "BUTLAST" "MEMBER-IF"
     "REDUCE" "SUBSTITUTE" "SUBSTITUTE-IF" "SUBSTITUTE-IF-NOT" "STRING=" "CHAR=" "ELT" "REVERSE" "MAPC"
     "LIST*" "APPLY" "EVERY" "SUBSEQ" "MAPHASH" "MAP-INTO" "COPY-SEQ" "SOME" "NRECONC" "REPLACE" "ASSOC"
     "NREVERSE" "MAP" "COERCE" "CONCATENATE" "MEMBER" "ADJOIN"
     "MAPCAR" "REMOVE" "REMOVE-IF" "REMOVE-IF-NOT"
     "SET-DIFFERENCE" "INTERSECTION" "SET-EXCLUSIVE-OR" "MAKE-SEQUENCE"
     "LIST-LENGTH" "DELETE-DUPLICATES" "REMOVE-DUPLICATES"
     "SORT" "STABLE-SORT" "EQUALP" "STRING-EQUAL" "STRING-UPCASE" "CHAR-UPCASE" "STRING-TRIM"
     "STRING-LEFT-TRIM" "STRING-RIGHT-TRIM"
     "STRING-DOWNCASE" "CHAR-DOWNCASE" "STRING<" "COPY-LIST" "NCONC" "LDIFF" "LAST" "APPEND" "SEARCH")
    (:standard :hash "MAKE-HASH-TABLE" "GETHASH" "REMHASH" "CLRHASH"
     "HASH-TABLE-COUNT" "HASH-TABLE-SIZE" "HASH-TABLE-TEST"
     "HASH-TABLE-P" "EQL" "EQUAL")))

(defun library-row-entries (row)
  ;; Entries are strings or lists. Markers are the only symbols.
  (loop for entry in (cdr row) unless (symbolp entry) collect entry))

(defun library-helper-names (&optional designators)
  (loop for row in *library-functions*
        when (eq designators (eq (cadr row) :designators))
          append (loop for entry in (library-row-entries row)
                       collect (library-entry-name entry))))

(defun make-world (&key (features '(:egcl :common-lisp :package-local-nicknames :ansi-cl)) evaluator)
  (let* ((w (%world :features (copy-list features) :%evaluator evaluator
                    ;; Objects with MAKE-LOAD-FORM are rebuilt at load time instead.
                    :%literal-validator (lambda (world value)
                                          (unless (load-form-tree-p value)
                                            (literal-graph world value)))))
         (cl (define-package w "COMMON-LISP" :nicknames '("CL"))))
    (setf (world-cl-package w) cl
          (world-keyword-package w) (find-package :keyword)
          (gethash "KEYWORD" (world-packages w)) (world-keyword-package w)
          (gethash (world-keyword-package w) (world-names w)) "KEYWORD")
    (dolist (key (append '(:internal :external :inherited) features))
      (when (keywordp key) (setf (gethash (symbol-name key) (world-keywords w)) key)))
    ;; Only syntax and operations with compatible expansion-time semantics.
    (dolist (s (append *composed-accessors* '(nil t quote function lambda let let* setq if progn prog1 declare ignore special type the simple-vector
                 &optional &rest &body &key &whole &environment &aux &allow-other-keys
                 list list* append nconc cons car cdr atom eq eql equal
                 + - * / = < > <= >= integer fixnum unsigned-byte signed-byte
                 notinline inline locally ftype optimize declaration
                 speed safety debug space compilation-speed ignorable dynamic-extent
                 assoc nth-value first second third fourth fifth sixth seventh eighth ninth tenth
                 rest nth nthcdr or and not cond case otherwise)))
      (import (list s) cl)
      (export (list s) cl)
      (setf (gethash s (world-symbols w)) "COMMON-LISP"))
    (dolist (setting *initial-special-defaults*) (export (intern (car setting) cl) cl))
    (dolist (row *library-constants*) (export (intern (car row) cl) cl))
    (dolist (row *library-functions*)
      (dolist (entry (library-row-entries row))
        (export (intern (library-entry-name entry) cl) cl)))
    (dolist (name '("TIME" "WITH-COMPILATION-UNIT" "WITH-STANDARD-IO-SYNTAX" "*READTABLE*" "*RANDOM-STATE*" "READTABLE" "READTABLEP"
                    "READTABLE-CASE" "COPY-READTABLE" "READ-FROM-STRING" "READ-PRESERVING-WHITESPACE"
                    "*READ-DEFAULT-FLOAT-FORMAT*" "*PRINT-PPRINT-DISPATCH*"
                    "WHEN" "UNLESS" "DEFPACKAGE" "IN-PACKAGE" "DEFUN" "DEFMACRO" "DEFTYPE"
                    "EVAL" "EVAL-WHEN" "DEFVAR" "DEFPARAMETER" "PUSH" "PUSHNEW" "ADJOIN" "POP" "DECF" "GENSYM" "*GENSYM-COUNTER*" "DEFCONSTANT" "DEFSTRUCT" "DEFCLASS" "DEFSETF"
                    "ROTATEF" "PSETF" "PSETQ" "SHIFTF" "DEFINE-MODIFY-MACRO" "DEFINE-SETF-EXPANDER" "SETF"
                    "DECLAIM" "PROCLAIM" "DEFINE-COMPILER-MACRO" "GET-SETF-EXPANSION" "CONSTANTP"
                    "LISTP" "ENDP" "CONSP" "NULL" "SYMBOL" "SYMBOLP" "CHARACTER" "CHARACTERP"
                    "BASE-CHAR" "BASE-STRING" "SIMPLE-BASE-STRING" "STANDARD-CHAR" "EXTENDED-CHAR" "1+" "1-"
                    "FUNCTIONP" "STRING" "STRINGP" "SIMPLE-STRING" "SIMPLE-STRING-P" "SIMPLE-VECTOR-P"
                    "MAPCAR" "REMOVE" "REMOVE-IF" "REMOVE-IF-NOT"
                    "SET-DIFFERENCE" "INTERSECTION" "SET-EXCLUSIVE-OR" "MAKE-SEQUENCE"
                    "LIST-LENGTH" "DELETE-DUPLICATES" "REMOVE-DUPLICATES"
                    "NREVERSE" "/=" "MAP" "CONCATENATE" "COERCE" "IDENTITY"
                    "COUNT" "COUNT-IF" "FIND" "FIND-IF" "POSITION" "POSITION-IF"
                    "WITH-INPUT-FROM-STRING" "MAKE-STRING-INPUT-STREAM" "FILE-POSITION"
                    "OPEN" "CLOSE" "WITH-OPEN-FILE" "WITH-OPEN-STREAM" "CONCATENATED-STREAM" "BROADCAST-STREAM" "READ-SEQUENCE" "EQUALP" "WRITE-BYTE" "READ-BYTE" "READ-CHAR" "PEEK-CHAR" "READ-LINE" "*READ-EVAL*"
                    "MAKE-CONCATENATED-STREAM" "CONCATENATED-STREAM-STREAMS"
                    "MAKE-BROADCAST-STREAM" "BROADCAST-STREAM-STREAMS"
                    "OPEN-STREAM-P" "FINISH-OUTPUT"
                    "FORCE-OUTPUT"
                    "MAKE-TWO-WAY-STREAM" "TWO-WAY-STREAM-INPUT-STREAM"
                    "TWO-WAY-STREAM-OUTPUT-STREAM" "MAKE-SYNONYM-STREAM" "SYNONYM-STREAM-SYMBOL"
                    "INPUT-STREAM-P" "OUTPUT-STREAM-P"
                    "TWO-WAY-STREAM" "ECHO-STREAM" "SYNONYM-STREAM" "STREAM" "STREAMP" "STREAM-ERROR" "STREAM-ERROR-STREAM" "END-OF-FILE"
                    "PRINT-NOT-READABLE" "PRINT-NOT-READABLE-OBJECT"
                    "PRINT-OBJECT" "PRINT-UNREADABLE-OBJECT" "*PRINT-READABLY*" "*PRINT-ESCAPE*"
                    "WITH-OUTPUT-TO-STRING" "MAKE-STRING-OUTPUT-STREAM" "GET-OUTPUT-STREAM-STRING" "PRINC" "WRITE-CHAR" "WRITE-STRING" "WRITE-LINE" "WRITE-SEQUENCE" "FRESH-LINE" "TERPRI"
                    "FORMAT" "TYPE-OF" "PATHNAMEP" "PATHNAME"
                    "*DEFAULT-PATHNAME-DEFAULTS*" "LOGICAL-PATHNAME" "USER-HOMEDIR-PATHNAME" "TRANSLATE-LOGICAL-PATHNAME" "ENSURE-DIRECTORIES-EXIST" "TRUENAME" "PROBE-FILE" "DIRECTORY" "FILE-WRITE-DATE"
                    "DELETE-FILE" "RENAME-FILE" "COMPILE" "COMPILE-FILE" "COMPILE-FILE-PATHNAME" "MAKE-PATHNAME" "PATHNAME-HOST" "PATHNAME-DEVICE" "PATHNAME-DIRECTORY" "PATHNAME-NAME" "PATHNAME-TYPE" "PATHNAME-VERSION" "WILD-PATHNAME-P" "PATHNAME-MATCH-P" "TRANSLATE-PATHNAME"
                    "PARSE-NAMESTRING" "NAMESTRING" "DIRECTORY-NAMESTRING" "FILE-NAMESTRING" "MAP-INTO" "TYPEP" "SUBTYPEP" "UPGRADED-ARRAY-ELEMENT-TYPE"
                    "MAKE-LOAD-FORM" "MAKE-LOAD-FORM-SAVING-SLOTS" "MACRO-FUNCTION" "MACROEXPAND" "MACROEXPAND-1" "MACROLET" "SYMBOL-MACROLET" "DEFINE-SYMBOL-MACRO"
                    "COMPILER-MACRO-FUNCTION" "CALL-ARGUMENTS-LIMIT" "LAMBDA-PARAMETERS-LIMIT" "MULTIPLE-VALUES-LIMIT" "INTERNAL-TIME-UNITS-PER-SECOND" "ARRAY-DIMENSION-LIMIT" "ARRAY-TOTAL-SIZE-LIMIT" "CHAR-CODE-LIMIT" "LAMBDA-LIST-KEYWORDS"
                    "MOST-POSITIVE-FIXNUM" "MOST-NEGATIVE-FIXNUM" "STRUCTURE-CLASS" "STRUCTURE-OBJECT" "RANDOM-STATE" "FILE-STREAM" "STRING-STREAM" "DEFINE-METHOD-COMBINATION" "CALL-METHOD" "MAKE-METHOD" "METHOD-COMBINATION" "MOST-POSITIVE-SHORT-FLOAT" "MOST-NEGATIVE-SHORT-FLOAT" "LEAST-POSITIVE-SHORT-FLOAT" "LEAST-NEGATIVE-SHORT-FLOAT" "LEAST-POSITIVE-NORMALIZED-SHORT-FLOAT" "LEAST-NEGATIVE-NORMALIZED-SHORT-FLOAT" "SHORT-FLOAT-EPSILON" "SHORT-FLOAT-NEGATIVE-EPSILON" "MOST-POSITIVE-SINGLE-FLOAT" "MOST-NEGATIVE-SINGLE-FLOAT" "LEAST-POSITIVE-SINGLE-FLOAT" "LEAST-NEGATIVE-SINGLE-FLOAT" "LEAST-POSITIVE-NORMALIZED-SINGLE-FLOAT" "LEAST-NEGATIVE-NORMALIZED-SINGLE-FLOAT" "SINGLE-FLOAT-EPSILON" "SINGLE-FLOAT-NEGATIVE-EPSILON" "MOST-POSITIVE-DOUBLE-FLOAT" "MOST-NEGATIVE-DOUBLE-FLOAT" "LEAST-POSITIVE-DOUBLE-FLOAT" "LEAST-NEGATIVE-DOUBLE-FLOAT" "LEAST-POSITIVE-NORMALIZED-DOUBLE-FLOAT" "LEAST-NEGATIVE-NORMALIZED-DOUBLE-FLOAT" "DOUBLE-FLOAT-EPSILON" "DOUBLE-FLOAT-NEGATIVE-EPSILON" "MOST-POSITIVE-LONG-FLOAT" "MOST-NEGATIVE-LONG-FLOAT" "LEAST-POSITIVE-LONG-FLOAT" "LEAST-NEGATIVE-LONG-FLOAT" "LEAST-POSITIVE-NORMALIZED-LONG-FLOAT" "LEAST-NEGATIVE-NORMALIZED-LONG-FLOAT" "LONG-FLOAT-EPSILON" "LONG-FLOAT-NEGATIVE-EPSILON" "PI" "ARRAY-RANK-LIMIT" "*FEATURES*" "*STANDARD-INPUT*" "*STANDARD-OUTPUT*" "*ERROR-OUTPUT*" "*TERMINAL-IO*"
                    "*DEBUG-IO*" "*QUERY-IO*" "*TRACE-OUTPUT*" "**" "***"
                    ;; The rest of the 978 COMMON-LISP symbols (CLHS 1.9). Some
                    ;; have no definition yet; every one must be external.
                    "++" "+++" "//" "///" "*BREAK-ON-SIGNALS*" "*MACROEXPAND-HOOK*"
                    "ADD-METHOD" "ALLOCATE-INSTANCE" "COMPILED-FUNCTION" "COMPILER-MACRO"
                    "COMPUTE-APPLICABLE-METHODS" "COPY-STRUCTURE" "CTYPECASE" "DESCRIBE-OBJECT"
                    "DISASSEMBLE" "DO-ALL-SYMBOLS" "ENSURE-GENERIC-FUNCTION" "FORMATTER"
                    "FUNCTION-KEYWORDS" "MAKE-INSTANCES-OBSOLETE" "NO-APPLICABLE-METHOD"
                    "NO-NEXT-METHOD" "PPRINT-EXIT-IF-LIST-EXHAUSTED" "PPRINT-LOGICAL-BLOCK"
                    "PPRINT-POP" "PROG2" "REMOVE-METHOD" "SHARED-INITIALIZE" "SLOT-MISSING"
                    "STANDARD" "STEP" "STRUCTURE" "TRACE" "UNTRACE"
                    "UPDATE-INSTANCE-FOR-DIFFERENT-CLASS" "UPDATE-INSTANCE-FOR-REDEFINED-CLASS"
                    "VARIABLE" "WITH-HASH-TABLE-ITERATOR"
                    "LISP-IMPLEMENTATION-TYPE" "LISP-IMPLEMENTATION-VERSION" "PROVIDE" "LOAD"
                    "CLASS" "CLASS-NAME" "FIND-CLASS" "CLASS-OF" "STANDARD-CLASS" "BUILT-IN-CLASS"
                    "STANDARD-OBJECT" "SEQUENCE" "ARRAY" "SIMPLE-ARRAY" "FLOAT" "RATIONAL"
                    "GENERIC-FUNCTION" "STANDARD-GENERIC-FUNCTION" "METHOD" "STANDARD-METHOD"
                    "FIND-METHOD" "METHOD-QUALIFIERS" "DEFGENERIC" "DEFMETHOD" "CALL-NEXT-METHOD" "NEXT-METHOD-P"
                    "WITH-ACCESSORS" "WITH-SLOTS" "SLOT-EXISTS-P" "SLOT-VALUE" "SLOT-BOUNDP" "SLOT-MAKUNBOUND"
                    "CHECK-TYPE" "HASH-TABLE" "CONTROL-ERROR" "RESTART" "RESTART-NAME"
                    "FIND-RESTART" "COMPUTE-RESTARTS" "INVOKE-RESTART" "INVOKE-RESTART-INTERACTIVELY"
                    "RESTART-CASE" "RESTART-BIND" "WITH-CONDITION-RESTARTS" "WITH-SIMPLE-RESTART"
                    "STORE-VALUE" "USE-VALUE" "CONTINUE" "ABORT" "MUFFLE-WARNING"
                    "DEFINE-CONDITION" "MAKE-CONDITION" "SIGNAL" "HANDLER-BIND" "IGNORE-ERRORS"
                    "CONDITION" "SERIOUS-CONDITION" "STORAGE-CONDITION" "SIMPLE-CONDITION" "SIMPLE-ERROR" "PARSE-ERROR" "READER-ERROR" "PROGRAM-ERROR" "PARSE-INTEGER" "DIGIT-CHAR-P" "EVERY" "SUBSEQ" "SOME" "NRECONC"
                    "SIMPLE-CONDITION-FORMAT-CONTROL" "SIMPLE-CONDITION-FORMAT-ARGUMENTS"
                    "WARN" "WARNING" "SIMPLE-WARNING" "STYLE-WARNING" "TYPE-ERROR" "SIMPLE-TYPE-ERROR"
                    "FLOATING-POINT-OVERFLOW" "FLOATING-POINT-UNDERFLOW"
                    "FLOATING-POINT-INEXACT" "FLOATING-POINT-INVALID-OPERATION"
                    "ARITHMETIC-ERROR" "DIVISION-BY-ZERO" "ARITHMETIC-ERROR-OPERATION" "ARITHMETIC-ERROR-OPERANDS"
                    "TYPE-ERROR-DATUM" "TYPE-ERROR-EXPECTED-TYPE"
                    "ERROR" "ECASE" "CCASE" "FLET" "LABELS" "COPY-LIST" "LDIFF" "LAST" "SORT" "STABLE-SORT" "STRING-EQUAL" "STRING-UPCASE" "CHAR-UPCASE" "STRING-TRIM" "STRING-LEFT-TRIM" "STRING-RIGHT-TRIM"
                                        "STRING-DOWNCASE" "CHAR-DOWNCASE" "STRING<" "HANDLER-CASE" "LOOP" "LOOP-FINISH" "DESTRUCTURING-BIND" "INCF"
                    "ASSERT" "MAKE-INSTANCE" "INITIALIZE-INSTANCE" "CHANGE-CLASS" "REINITIALIZE-INSTANCE" "ODDP" "EVENP" "PLUSP" "ZEROP" "SEARCH" "CONSTANTLY" "RANDOM" "DOCUMENTATION" "MAKE-PACKAGE" "UNEXPORT" "RENAME-PACKAGE" "FUNCALL" "VECTOR"
                    "ADJUSTABLE-ARRAY-P" "ARRAY-HAS-FILL-POINTER-P" "FILL-POINTER"
                    "MAKE-HASH-TABLE" "GETHASH" "MAPHASH" "REMHASH" "CLRHASH" "HASH-TABLE-P"
                    "HASH-TABLE-COUNT" "HASH-TABLE-SIZE" "HASH-TABLE-TEST"
                    "VECTOR-PUSH" "VECTOR-PUSH-EXTEND" "VECTOR-POP"
                    "VECTORP" "BIT" "SBIT" "BIT-VECTOR" "SIMPLE-BIT-VECTOR" "BIT-VECTOR-P" "SIMPLE-BIT-VECTOR-P" "COPY-SEQ"
                    "ACONS" "COPY-TREE" "MAKE-LIST" "PAIRLIS" "BUTLAST" "MEMBER-IF" "REDUCE" "SUBSTITUTE" "SUBSTITUTE-IF" "SUBSTITUTE-IF-NOT"
                    "INTEGERP" "ABS" "GCD" "INTEGER-LENGTH" "MINUSP" "CHAR=" "STRING="
                    "MAKE-ARRAY" "MAKE-STRING" "LENGTH" "SVREF" "ARRAY-TOTAL-SIZE" "ARRAY-ELEMENT-TYPE"
                    "ARRAY-DIMENSIONS" "ARRAY-DISPLACEMENT" "ROW-MAJOR-AREF"
                    "PROG" "PROG*" "BLOCK" "RETURN-FROM" "TAGBODY" "GO" "CATCH" "THROW" "UNWIND-PROTECT"
                    "VALUES" "VALUES-LIST" "MULTIPLE-VALUE-LIST" "MULTIPLE-VALUE-CALL" "MULTIPLE-VALUE-BIND" "MULTIPLE-VALUE-PROG1" "MULTIPLE-VALUE-SETQ" "DOTIMES" "DOLIST" "DO" "DO*" "CHAR" "SCHAR" "CHAR-CODE" "CODE-CHAR" "AREF" "LOGAND" "BYTE" "LDB" "RETURN"
                    "LOGIOR" "LOGXOR" "LOGANDC2" "ASH" "EXPT" "CEILING" "MAX" "MOD" "MIN" "LOGNOT" "LOGBITP" "ELT" "REVERSE" "MAPC" "REPLACE"
                    "NUMERATOR" "DENOMINATOR" "REAL" "NUMBER" "BOOLEAN" "COMPLEX" "COMPLEXP" "REALPART" "IMAGPART"
                    "RATIO" "BIGNUM" "SHORT-FLOAT" "SINGLE-FLOAT" "DOUBLE-FLOAT" "LONG-FLOAT" "TYPECASE" "ETYPECASE" "KEYWORD" "SATISFIES" "MEMBER" "COPY-SYMBOL" "EXPORT" "IMPORT" "UNINTERN"
                    "SHADOW" "SHADOWING-IMPORT" "PACKAGE-SHADOWING-SYMBOLS"
                    "GET" "GETF" "REMF" "REMPROP" "SYMBOL-PLIST" "PROGV" "SET" "SYMBOL-VALUE" "FDEFINITION" "FBOUNDP" "FMAKUNBOUND" "SYMBOL-FUNCTION" "BOUNDP" "MAKUNBOUND"
                    "CELL-ERROR" "CELL-ERROR-NAME" "UNBOUND-VARIABLE" "UNDEFINED-FUNCTION"
                    "UNBOUND-SLOT" "SLOT-UNBOUND"
                    "PACKAGE-ERROR" "PACKAGE-ERROR-PACKAGE" "FILE-ERROR" "FILE-ERROR-PATHNAME"
                    "DO-SYMBOLS" "DO-EXTERNAL-SYMBOLS" "WITH-PACKAGE-ITERATOR" "LOAD-TIME-VALUE" "DELETE-PACKAGE"
                    "PACKAGE-USE-LIST" "PACKAGE-USED-BY-LIST" "USE-PACKAGE" "UNUSE-PACKAGE"
                    "LIST-ALL-PACKAGES" "PACKAGE" "PACKAGEP" "PACKAGE-NAME" "PACKAGE-NICKNAMES" "*PACKAGE*"
                    "APPLY" "FIND-PACKAGE" "FIND-SYMBOL" "INTERN" "MAKE-SYMBOL" "SYMBOL-NAME" "KEYWORDP" "SYMBOL-PACKAGE"))
      (export (intern name cl) cl))
    (define-package w "EGCL-PRIM"
                    :exports '("SINGLE-BITS" "BITS-SINGLE" "WORDS-DOUBLE" "DOUBLE-LOW" "DOUBLE-HIGH" "INSTALL-CODE" "ADLER32-BLOCK" "COPY-OCTETS" "TRY-STREAM-CHAR" "TRY-STRING-SLICE" "MAKE-PACKED-VECTOR" "PACKED-VECTOR-KIND" "MAKE-BASE-STRING" "BASE-STRING-STORAGE-P" "COPY-CHARACTERS" "EQUAL-CHARACTERS" "EQUAL-OCTETS" "HASH-CHARACTERS" "FLOAT-CONTROL" "TRY-FLOAT-SQRT" "FOREIGN-OPERATION" "ATOMIC-OPERATION" "SOCKET-OPERATION" "INFLATE" "CRYPTO-BLOCK" "CLOSURE-CAPTURE" "COPY-INSTANCE" "INSTANCE-LAYOUT-ID" "REQUEST-GC" "WEAK-REFERENCE" "CLOCK" "U16LE" "PINNED-SYMBOL-INDEX"))
    (define-package w "EGCL" :interns '("%EXIT" "%SAVE-IMAGE" "%STORE-DOCUMENTATION" "*COMPILATION-UNIT*"
                                         ;; PATHNAME of a file stream (lisp/input.lisp).
                                         "FILE-STREAM-PATHNAME"))
    (define-package w "EGCL-FIBER" :use '("CL")
                    :exports '("LIST-ALL-FIBERS" "PRINT-FIBER-BACKTRACE" "FIBER-STILL-RUNNING"
                              "FIBER-PIN" "FIBER-UNPIN" "FIBER-CAN-YIELD-P" "WITH-FIBER-PINNED" "*PINNED-BLOCKING-ACTION*"
                              "FIBER-CANCELLED" "CANCEL-FIBER" "FIBER-CANCELLATION-REQUESTED-P" "CHECK-FIBER-CANCELLATION" "FIBER-SLEEP" "FIBER-PARK"
                              "FIBER" "SCHEDULER-GROUP" "FIBER-ERROR" "FIBER-ERROR-FIBER" "FIBER-ERROR-CAUSE"
                              "MAKE-FIBER" "FIBER-P" "CURRENT-FIBER" "FIBER-NAME"
                              "FIBER-STATE" "FIBER-ALIVE-P" "FIBER-CARRIER-THREAD" "FIBER-YIELD"
                              "FIBER-JOIN" "FIBER-RESULT" "FIBER-ERROR-P" "SCHEDULER-GROUP-P"
                              "SCHEDULER-GROUP-CARRIERS" "START-FIBERS" "SUBMIT-FIBER" "FINISH-FIBERS"
                              "RUN-FIBERS" "FIBER-GROUP-DONE-P"))
    (define-package w "EGCL-THREAD" :nicknames '("EGCL-THREADS") :use '("CL")
                    :exports '("MAKE-THREAD" "JOIN-THREAD" "CURRENT-THREAD" "THREAD-NAME" "THREAD-ALIVE-P" "ALL-THREADS" "THREAD-YIELD" "INTERRUPT-THREAD" "PRINT-THREAD-BACKTRACE"
                               "FRAME-MARK" "CAPTURE-FRAMES" "REINSTATE-FRAMES"
                               "MAKE-MUTEX" "MUTEX-P" "GRAB-MUTEX" "RELEASE-MUTEX" "MAKE-CONDITION-VARIABLE" "CONDITION-VARIABLE-P" "CONDITION-WAIT" "CONDITION-NOTIFY" "CONDITION-BROADCAST" "MUTEX" "CONDITION-VARIABLE" "WITH-MUTEX" "BARRIER" "THREAD" "THREAD-P"))
    (define-package w "EGCL-FFI" :use '("CL") :interns '("LOAD-EMBEDDED-LIBRARY")
                    :exports '("FFI-ERROR" "FOREIGN-POINTER" "FOREIGN-LIBRARY" "FOREIGN-CALLBACK"
                               "POINTERP" "FOREIGN-LIBRARY-P" "FOREIGN-CALLBACK-P"
                               "MAKE-POINTER" "POINTER-ADDRESS" "POINTER-EQ" "NULL-POINTER" "NULL-POINTER-P" "INC-POINTER"
                               "FOREIGN-ALLOC" "FOREIGN-FREE" "MEM-REF" "MEM-SET"
                               "MAKE-SHAREABLE-BYTE-VECTOR" "WITH-POINTER-TO-VECTOR-DATA"
                               "FOREIGN-TYPE-SIZE" "FOREIGN-TYPE-ALIGNMENT"
                               "LOAD-FOREIGN-LIBRARY" "CLOSE-FOREIGN-LIBRARY" "FOREIGN-SYMBOL-POINTER"
                               "EMBED-FOREIGN-LIBRARY" "EMBEDDED-FOREIGN-LIBRARIES" "EMBEDDED-FOREIGN-LIBRARY-P"
                               "FOREIGN-CALL" "FOREIGN-CALL-BUFFERED"
                               "MAKE-CALLBACK" "CALLBACK-POINTER" "FREE-CALLBACK" "CALLBACK-ERROR"))
    (define-package w "EGCL-EXT" :exports '("MAP-READTABLE-MACRO-CHARACTERS" "READTABLE-BASE-CHAR-PREFERENCE" "INTERRUPT-CONDITION" "PACKAGE-LOCKED-ERROR" "*DEFAULT-EXTERNAL-FORMAT*" "*IGNORE-PACKAGE-LOCKS*" "WITHOUT-PACKAGE-LOCKS" "WITH-UNLOCKED-PACKAGES" "COMPILER-WARNING" "COMPILER-STYLE-WARNING" "UNDEFINED-VARIABLE-WARNING" "UNDEFINED-FUNCTION-WARNING" "ARGUMENT-COUNT-WARNING" "UNUSED-VARIABLE-WARNING" "IGNORED-VARIABLE-WARNING" "COMPILER-DIAGNOSTIC-NAME" "COMPILER-DIAGNOSTIC-CONTEXT" "HASH-TABLE-WEAKNESS" "FUNCALLABLE-STANDARD-CLASS" "FUNCALLABLE-STANDARD-OBJECT" "FUNCALLABLE-INSTANCE-FUNCTION" "SET-FUNCALLABLE-INSTANCE-FUNCTION" "EXIT" "SAVE-LISP-AND-DIE" "*INIT-HOOKS*" "*GRAY-STREAM-DISPATCH*" "*INVOKE-DEBUGGER-HOOK*" "RAW-COMMAND-LINE-ARGUMENTS" "RUN-PROGRAM" "EMBED-FILE" "EMBEDDED-FILE-P" "EMBEDDED-FILES" "EVENTS-START" "EVENTS-STOP" "EVENTS-COUNT" "EVENTS-RESET" "EVENTS-REPORT" "EVENTS-JSON" "EVENTS-SUMMARY" "DUMP-THREADS" "RETAINING-PATH" "DIAGNOSTIC-REPORT" "FLIGHT-JSON" "WATCHDOG-KICK" "MEMORY-SNAPSHOT" "MEMORY-DIFF" "ADD-PACKAGE-LOCAL-NICKNAME" "REMOVE-PACKAGE-LOCAL-NICKNAME" "PACKAGE-LOCAL-NICKNAMES" "PACKAGE-LOCALLY-NICKNAMED-BY-LIST" "FLOAT-TRAPS" "SET-FLOAT-TRAPS" "FUNCTION-TIER" "FUNCTION-INVOKE-COUNT" "EXPLAIN-OPTIMIZATION" "GENERIC-METHOD-PROFILE" "GENERIC-RECEIVER-PROFILE" "GENERIC-RECEIVER-PROFILE-COUNT" "GENERIC-RECEIVER-PROFILE-DISTINCT-COUNT" "GETENV" "SETENV" "UNSETENV" "GETCWD" "CHDIR" "DELETE-DIRECTORY"))
    (define-package w "EGCL-CLTL2"
                    :exports '("VARIABLE-INFORMATION" "FUNCTION-INFORMATION"
                               "DECLARATION-INFORMATION" "AUGMENT-ENVIRONMENT"
                               "DEFINE-DECLARATION" "PARSE-MACRO" "ENCLOSE"))
    ;; The metaobject protocol (AMOP), named as the old Evergreen named it.
    (define-package w "EGCL-MOP"
                    ;; AMOP's names for EGCL-EXT's funcallable metaclass and its default superclass.
                    :imports (list (intern "FUNCALLABLE-STANDARD-CLASS" (lookup-package w "EGCL-EXT"))
                                   (intern "FUNCALLABLE-STANDARD-OBJECT" (lookup-package w "EGCL-EXT")))
                    :exports '("CLASS-DIRECT-SUPERCLASSES" "CLASS-DIRECT-SUBCLASSES" "CLASS-PRECEDENCE-LIST" "CLASS-DIRECT-SLOTS" "CLASS-SLOTS" "CLASS-DIRECT-DEFAULT-INITARGS" "CLASS-DEFAULT-INITARGS" "CLASS-FINALIZED-P" "FINALIZE-INHERITANCE" "CLASS-PROTOTYPE" "SLOT-DEFINITION-NAME" "SLOT-DEFINITION-INITARGS" "SLOT-DEFINITION-INITFORM" "SLOT-DEFINITION-INITFUNCTION" "SLOT-DEFINITION-TYPE" "SLOT-DEFINITION-ALLOCATION" "SLOT-DEFINITION-READERS" "SLOT-DEFINITION-WRITERS" "SLOT-DEFINITION-LOCATION" "INTERN-EQL-SPECIALIZER" "EQL-SPECIALIZER-OBJECT"
                               "GENERIC-FUNCTION-METHODS" "GENERIC-FUNCTION-NAME" "GENERIC-FUNCTION-LAMBDA-LIST" "GENERIC-FUNCTION-ARGUMENT-PRECEDENCE-ORDER" "GENERIC-FUNCTION-METHOD-CLASS" "METHOD-SPECIALIZERS" "METHOD-GENERIC-FUNCTION"
                               "FIND-METHOD-COMBINATION" "GENERIC-FUNCTION-DECLARATIONS" "GENERIC-FUNCTION-METHOD-COMBINATION"
                               "METHOD-FUNCTION" "METHOD-LAMBDA-LIST"
                               "SPECIALIZER-DIRECT-METHODS" "SPECIALIZER-DIRECT-GENERIC-FUNCTIONS" "COMPUTE-APPLICABLE-METHODS-USING-CLASSES" "COMPUTE-CLASS-PRECEDENCE-LIST" "ENSURE-CLASS"
                               "DIRECT-SLOT-DEFINITION-CLASS" "EFFECTIVE-SLOT-DEFINITION-CLASS"
                               "VALIDATE-SUPERCLASS" "SLOT-VALUE-USING-CLASS" "SLOT-BOUNDP-USING-CLASS"
                               "SLOT-MAKUNBOUND-USING-CLASS" "COMPUTE-SLOTS" "COMPUTE-EFFECTIVE-SLOT-DEFINITION"
                               "COMPUTE-DEFAULT-INITARGS" "FUNCALLABLE-STANDARD-CLASS" "FUNCALLABLE-STANDARD-OBJECT"
                               ;; EGCL's: DEFGENERIC :GENERIC-FUNCTION-CLASS expands into it.
                               "SET-GENERIC-FUNCTION-CLASS"
                               ;; What COMPILE-FILE emits for MAKE-LOAD-FORM objects.
                               "DEFINE-LOAD-FORM-OBJECT" "LOAD-FORM-OBJECT"
                               "FORWARD-REFERENCED-CLASS" "METAOBJECT" "SPECIALIZER" "EQL-SPECIALIZER" "SLOT-DEFINITION" "DIRECT-SLOT-DEFINITION" "EFFECTIVE-SLOT-DEFINITION" "STANDARD-SLOT-DEFINITION" "STANDARD-DIRECT-SLOT-DEFINITION" "STANDARD-EFFECTIVE-SLOT-DEFINITION")
                    ;; What the standard SLOT-...-USING-CLASS methods call.
                    :interns '("SET-CLASS-NAME" "STANDARD-SLOT-VALUE" "STANDARD-WRITE-SLOT" "STANDARD-SLOT-BOUNDP"
                               "STANDARD-SLOT-MAKUNBOUND"
                               "STANDARD-COMPUTE-SLOTS" "STANDARD-EFFECTIVE-SLOT"
                               "STANDARD-COMPUTE-DEFAULT-INITARGS"
                               ;; The reader's #S.
                               "READ-STRUCTURE" "STRUCTURE-PARTS"
                               ;; Runtime array element types.
                               "EXPAND-TYPE"
                               ;; The old Evergreen's DEFTYPE registry.
                               "*TYPE-EXPANDERS*"))
    ;; Ports read that registry as CL::*TYPE-EXPANDERS*, internal to CL as
    ;; in the old Evergreen (introspect-environment's TYPEXPAND).
    (import (list (target-symbol w "EGCL-MOP" "*TYPE-EXPANDERS*" t)) (world-cl-package w))
    (define-package w "COMMON-LISP-USER" :nicknames '("CL-USER") :use '("CL")
                    :imports (list (intern "EXIT" (lookup-package w "EGCL-EXT"))))
    (select-package w "CL-USER")
    w))

;;; Bootstrap host boundary. SBCL is the primary host. Any other ANSI
;;; host, such as an older EGCL on a target without an SBCL port, must
;;; produce the same artifacts, so these definitions use only portable
;;; arithmetic outside the SBCL branches.

(defun ieee-bits (x precision exponent-bits)
  "Encode a finite float as an IEEE 754 interchange bit pattern."
  (let* ((bias (1- (ash 1 (1- exponent-bits))))
         (sign (if (minusp (float-sign x)) (ash 1 (+ precision exponent-bits -1)) 0)))
    (if (zerop x)
        sign
        (multiple-value-bind (m e) (integer-decode-float x)
          ;; Subnormal inputs may decode with fewer significant digits.
          (loop while (< m (ash 1 (1- precision))) do (setf m (ash m 1) e (1- e)))
          (let ((biased (+ e (1- precision) bias)))
            (when (>= biased (1- (ash 1 exponent-bits)))
              (error "Non-finite float ~S" x))
            (logior sign
                    (if (plusp biased)
                        (logior (ash biased (1- precision)) (- m (ash 1 (1- precision))))
                        (ash m (1- biased)))))))))

(defun ieee-float (bits precision exponent-bits type)
  "Decode a finite IEEE 754 interchange bit pattern as a float of TYPE."
  (let* ((bias (1- (ash 1 (1- exponent-bits))))
         (fraction (ldb (byte (1- precision) 0) bits))
         (biased (ldb (byte exponent-bits (1- precision)) bits))
         (magnitude
           (cond ((= biased (1- (ash 1 exponent-bits)))
                  (error "Non-finite float bits #x~X" bits))
                 ((zerop biased)
                  (scale-float (coerce fraction type) (- 1 bias (1- precision))))
                 (t (scale-float (coerce (+ fraction (ash 1 (1- precision))) type)
                                 (- biased bias (1- precision)))))))
    (if (logbitp (+ precision exponent-bits -1) bits) (- magnitude) magnitude)))

(defun host-single-float-bits (x)
  #+sbcl (ldb (byte 32 0) (sb-kernel:single-float-bits x))
  #-sbcl (ieee-bits x 24 8))

(defun host-double-float-bits (x)
  #+sbcl (ldb (byte 64 0) (sb-kernel:double-float-bits x))
  #-sbcl (ieee-bits x 53 11))

(defun host-make-single-float (bits)
  #+sbcl (sb-kernel:make-single-float (if (logbitp 31 bits) (- bits (ash 1 32)) bits))
  #-sbcl (ieee-float (ldb (byte 32 0) bits) 24 8 'single-float))

(defun host-make-double-float (bits)
  #+sbcl (sb-kernel:make-double-float (let ((hi (ldb (byte 32 32) bits)))
                                        (if (logbitp 31 hi) (- hi (ash 1 32)) hi))
                                      (ldb (byte 32 0) bits))
  #-sbcl (ieee-float (ldb (byte 64 0) bits) 53 11 'double-float))

;;; EGCL binds its script arguments in the top-level environment only,
;;; so capture them while loading.
#+egcl-host
(defvar *host-arguments* cl-user::*command-line-args*)

(defun host-argv ()
  "The host program name followed by the user arguments."
  #+sbcl sb-ext:*posix-argv*
  #+egcl-host (cons "egcl" *host-arguments*)
  #-(or sbcl egcl egcl-host) (error "Unsupported bootstrap host"))

(defun host-utf-8-octets (string)
  (let ((out (make-array (length string) :element-type '(unsigned-byte 8)
                                         :adjustable t :fill-pointer 0)))
    (loop for ch across string
          for c = (char-code ch)
          do (flet ((put (n) (vector-push-extend n out)))
               (cond ((< c #x80) (put c))
                     ((< c #x800) (put (logior #xc0 (ash c -6)))
                      (put (logior #x80 (ldb (byte 6 0) c))))
                     ((< c #x10000) (put (logior #xe0 (ash c -12)))
                      (put (logior #x80 (ldb (byte 6 6) c)))
                      (put (logior #x80 (ldb (byte 6 0) c))))
                     (t (put (logior #xf0 (ash c -18)))
                        (put (logior #x80 (ldb (byte 6 12) c)))
                        (put (logior #x80 (ldb (byte 6 6) c)))
                        (put (logior #x80 (ldb (byte 6 0) c)))))))
    (coerce out '(simple-array (unsigned-byte 8) (*)))))

(defun host-home-directory ()
  "The user's home directory as a namestring without a trailing slash."
  #+sbcl (sb-ext:posix-getenv "HOME")
  #-sbcl (string-right-trim "/" (namestring (user-homedir-pathname))))

(defun host-run-program (program args out err)
  "Run PROGRAM, searching PATH, and return its exit code or -1."
  #+sbcl (let ((process (sb-ext:run-program program args :search t
                                            :input nil :output out :error err)))
           (if (eq (sb-ext:process-status process) :exited)
               (sb-ext:process-exit-code process)
               -1))
  #-sbcl (progn out err (error "Cannot run ~A on this bootstrap host" program)))

(defun host-binary-output ()
  "An octet stream on file descriptor 1."
  #+sbcl (sb-sys:make-fd-stream 1 :output t :element-type '(unsigned-byte 8))
  #-sbcl (open "/dev/stdout" :direction :output :element-type '(unsigned-byte 8)
                             :if-exists :append))

(defun host-close-binary-output (stream)
  "Close STREAM so the reader of file descriptor 1 sees end of file."
  (close stream)
  ;; EGCL opened a second descriptor by name, so close the original too.
  #+egcl-host
  (egcl-ffi:foreign-call (egcl-ffi:foreign-symbol-pointer "close" nil) :int '(:int) '(1)))

(defun host-toplevel (function)
  "Run FUNCTION as the program. HOST-EXIT with code 0 unwinds to here."
  (catch 'host-exit (funcall function)))

(defun host-exit (code)
  #+sbcl (sb-ext:exit :code code)
  ;; Legacy bootstrap hosts predate EGCL-EXT:EXIT.
  #+egcl-host
  (progn (finish-output *standard-output*)
         (finish-output *error-output*)
         (egcl-ffi:foreign-call (egcl-ffi:foreign-symbol-pointer "exit" nil)
                                :void '(:int) (list code)))
  ;; Other hosts report failure through an unhandled error, which they
  ;; turn into a nonzero process status.
  #-(or sbcl egcl egcl-host) (if (zerop code) (throw 'host-exit nil) (error "egcl: exit ~D" code)))
