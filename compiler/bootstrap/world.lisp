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
  (symbols (make-hash-table))
  (plists (make-hash-table :test #'eq))
  (documentation (make-hash-table :test #'equal))
  (features '(:egcl :common-lisp :ansi-cl))
  evaluator literal-validator feature-reader current number-package vector-package hash-package sequence-package condition-package condition-plans stream-package input-package
  pathname-reader
  (pathname-literals (make-hash-table :test #'eq))
  reader-package package-library (keywords (make-hash-table :test #'equal))
  mop-package class-plans generics (method-count 0) (replacement-count 0))

(defun read-physical-path (world text)
  (let* ((reader (world-pathname-reader world))
         (path (if reader (funcall reader text) (pathname text))))
    (setf (gethash path (world-pathname-literals world)) (list text))
    path))

(defun lookup-package (world name)
  (or (gethash name (world-packages world))
      (error "No target package ~S" name)))

(defun select-package (world name)
  (setf (world-current world) (lookup-package world name)))

(defun make-private-package (world)
  ;; A session may rebind *GENSYM-COUNTER*. Other worlds can still
  ;; own physical packages in the same host registry.
  (loop for name = (format nil "EGCL.XC.~D" (incf (world-private-package-index world)))
        unless (find-package name) return (make-package name :use nil)))

(defun define-package (world name &key nicknames use exports shadows shadowing-imports imports interns)
  (dolist (alias (cons name nicknames))
    (when (gethash alias (world-packages world))
      (error "Duplicate target package name ~A" alias)))
  (let ((packages (mapcar (lambda (n) (lookup-package world n)) use))
        (pkg (if (world-resident world) (make-package name :nicknames nicknames :use nil)
                 (make-private-package world))))
    ;; Resolve conflicts before importing any inherited names. SHADOW
    ;; must create local symbols even for the names T and NIL.
    (shadow shadows pkg)
    (shadowing-import shadowing-imports pkg)
    (use-package packages pkg)
    (import imports pkg)
    (dolist (s interns) (intern s pkg))
    (dolist (s exports) (export (intern s pkg) pkg))
    (setf (gethash pkg (world-names world)) name)
    (dolist (alias (cons name nicknames))
      (setf (gethash alias (world-packages world)) pkg))
    pkg))

(defun target-symbol (world package name &optional internal)
  (let ((pkg (if package (lookup-package world package) (world-current world))))
    (multiple-value-bind (symbol status) (find-symbol name pkg)
      ;; INTERN repeats FIND-SYMBOL for an accessible name. Even on a
      ;; hit, register keywords in this world and enforce package access.
      (cond ((eq pkg (world-keyword-package world))
             (setf (gethash name (world-keywords world))
                   (if status symbol (intern name pkg))))
            ((eq status :external) symbol)
            ((and (or internal (null package))
                  (not (eq pkg (world-cl-package world))))
             (if status (values symbol status) (intern name pkg)))
            (t (error "Unavailable target symbol ~A:~A"
                      (gethash pkg (world-names world)) name))))))

(defparameter *composed-accessors*
  '(caar cadr cdar cddr
    caaar caadr cadar caddr cdaar cdadr cddar cdddr
    caaaar caaadr caadar caaddr cadaar cadadr caddar cadddr
    cdaaar cdaadr cdadar cdaddr cddaar cddadr cdddar cddddr))

(defparameter *file-defaults*
  '(("*COMPILE-FILE-PATHNAME*" nil) ("*COMPILE-FILE-TRUENAME*" nil)
    ("*LOAD-PATHNAME*" nil) ("*LOAD-TRUENAME*" nil)
    ("*COMPILE-PRINT*" nil) ("*COMPILE-VERBOSE*" nil)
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

(defun make-world (&key (features '(:egcl :common-lisp :ansi-cl)) evaluator)
  (let* ((w (%world :features (copy-list features) :evaluator evaluator
                    :literal-validator (lambda (world value) (literal-graph world value))))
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
    (dolist (setting (append *io-defaults* *file-defaults*)) (export (intern (car setting) cl) cl))
    (dolist (name '("WITH-COMPILATION-UNIT" "WITH-STANDARD-IO-SYNTAX" "*READTABLE*" "READTABLE" "READTABLEP"
                    "READTABLE-CASE" "COPY-READTABLE" "READ-FROM-STRING" "READ-PRESERVING-WHITESPACE"
                    "*READ-DEFAULT-FLOAT-FORMAT*" "*PRINT-PPRINT-DISPATCH*"
                    "WHEN" "UNLESS" "DEFPACKAGE" "IN-PACKAGE" "DEFUN" "DEFMACRO" "DEFTYPE"
                    "EVAL" "EVAL-WHEN" "DEFVAR" "DEFPARAMETER" "PUSH" "PUSHNEW" "ADJOIN" "POP" "DECF" "GENSYM" "*GENSYM-COUNTER*" "DEFCONSTANT" "DEFSTRUCT" "DEFCLASS" "DEFSETF"
                    "ROTATEF" "DEFINE-MODIFY-MACRO" "DEFINE-SETF-EXPANDER" "SETF"
                    "DECLAIM" "DEFINE-COMPILER-MACRO" "GET-SETF-EXPANSION" "CONSTANTP"
                    "LISTP" "ENDP" "CONSP" "NULL" "SYMBOL" "SYMBOLP" "CHARACTER" "CHARACTERP"
                    "BASE-CHAR" "STANDARD-CHAR" "EXTENDED-CHAR" "1+" "1-"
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
                    "TWO-WAY-STREAM" "SYNONYM-STREAM" "STREAM" "STREAMP" "STREAM-ERROR" "STREAM-ERROR-STREAM" "END-OF-FILE"
                    "PRINT-NOT-READABLE" "PRINT-NOT-READABLE-OBJECT"
                    "PRINT-OBJECT" "PRINT-UNREADABLE-OBJECT" "*PRINT-READABLY*" "*PRINT-ESCAPE*"
                    "WITH-OUTPUT-TO-STRING" "MAKE-STRING-OUTPUT-STREAM" "GET-OUTPUT-STREAM-STRING" "PRINC" "WRITE-CHAR" "WRITE-STRING" "WRITE-LINE" "WRITE-SEQUENCE" "FRESH-LINE" "TERPRI"
                    "FORMAT" "TYPE-OF" "PATHNAMEP" "PATHNAME"
                    "*DEFAULT-PATHNAME-DEFAULTS*" "LOGICAL-PATHNAME" "USER-HOMEDIR-PATHNAME" "TRANSLATE-LOGICAL-PATHNAME" "ENSURE-DIRECTORIES-EXIST" "TRUENAME" "PROBE-FILE" "DIRECTORY" "FILE-WRITE-DATE"
                    "DELETE-FILE" "RENAME-FILE" "COMPILE-FILE" "COMPILE-FILE-PATHNAME" "MAKE-PATHNAME" "PATHNAME-HOST" "PATHNAME-DEVICE" "PATHNAME-DIRECTORY" "PATHNAME-NAME" "PATHNAME-TYPE" "PATHNAME-VERSION" "WILD-PATHNAME-P" "PATHNAME-MATCH-P" "TRANSLATE-PATHNAME"
                    "PARSE-NAMESTRING" "NAMESTRING" "DIRECTORY-NAMESTRING" "FILE-NAMESTRING" "MAP-INTO" "TYPEP" "SUBTYPEP" "UPGRADED-ARRAY-ELEMENT-TYPE"
                    "MAKE-LOAD-FORM" "MACROEXPAND" "MACROEXPAND-1" "MACROLET" "SYMBOL-MACROLET"
                    "COMPILER-MACRO-FUNCTION" "CALL-ARGUMENTS-LIMIT" "ARRAY-DIMENSION-LIMIT" "ARRAY-TOTAL-SIZE-LIMIT" "CHAR-CODE-LIMIT" "LAMBDA-LIST-KEYWORDS"
                    "MOST-POSITIVE-FIXNUM" "MOST-NEGATIVE-FIXNUM" "*FEATURES*" "*STANDARD-INPUT*" "*STANDARD-OUTPUT*" "*ERROR-OUTPUT*" "*TERMINAL-IO*"
                    "*DEBUG-IO*" "*QUERY-IO*" "*TRACE-OUTPUT*" "**" "***"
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
                    "CONDITION" "SERIOUS-CONDITION" "SIMPLE-CONDITION" "SIMPLE-ERROR" "PARSE-ERROR" "READER-ERROR" "PROGRAM-ERROR" "PARSE-INTEGER" "DIGIT-CHAR-P" "EVERY" "SUBSEQ" "SOME" "NRECONC"
                    "SIMPLE-CONDITION-FORMAT-CONTROL" "SIMPLE-CONDITION-FORMAT-ARGUMENTS"
                    "WARN" "WARNING" "SIMPLE-WARNING" "STYLE-WARNING" "TYPE-ERROR" "SIMPLE-TYPE-ERROR"
                    "TYPE-ERROR-DATUM" "TYPE-ERROR-EXPECTED-TYPE"
                    "ERROR" "ECASE" "FLET" "LABELS" "COPY-LIST" "LDIFF" "LAST" "SORT" "STABLE-SORT" "STRING-EQUAL" "STRING-UPCASE" "CHAR-UPCASE" "STRING-TRIM" "STRING-LEFT-TRIM" "STRING-RIGHT-TRIM"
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
                    "BLOCK" "RETURN-FROM" "TAGBODY" "GO" "CATCH" "THROW" "UNWIND-PROTECT"
                    "VALUES" "VALUES-LIST" "MULTIPLE-VALUE-LIST" "MULTIPLE-VALUE-CALL" "MULTIPLE-VALUE-BIND" "MULTIPLE-VALUE-PROG1" "DOTIMES" "DOLIST" "DO" "DO*" "CHAR" "SCHAR" "CHAR-CODE" "CODE-CHAR" "AREF" "LOGAND" "BYTE" "LDB" "RETURN"
                    "LOGIOR" "LOGXOR" "LOGANDC2" "ASH" "EXPT" "CEILING" "MAX" "MOD" "MIN" "LOGNOT" "LOGBITP" "ELT" "REVERSE" "MAPC" "REPLACE"
                    "NUMERATOR" "DENOMINATOR" "REAL" "NUMBER" "BOOLEAN" "COMPLEX" "COMPLEXP" "REALPART" "IMAGPART"
                    "RATIO" "SHORT-FLOAT" "SINGLE-FLOAT" "DOUBLE-FLOAT" "LONG-FLOAT" "TYPECASE" "ETYPECASE" "KEYWORD" "SATISFIES" "MEMBER" "COPY-SYMBOL" "EXPORT" "IMPORT" "UNINTERN"
                    "SHADOW" "SHADOWING-IMPORT" "PACKAGE-SHADOWING-SYMBOLS"
                    "GET" "GETF" "REMPROP" "SYMBOL-PLIST" "PROGV" "SET" "SYMBOL-VALUE" "FDEFINITION" "FMAKUNBOUND" "SYMBOL-FUNCTION" "BOUNDP" "MAKUNBOUND"
                    "CELL-ERROR" "CELL-ERROR-NAME" "UNBOUND-VARIABLE" "UNDEFINED-FUNCTION"
                    "PACKAGE-ERROR" "PACKAGE-ERROR-PACKAGE" "FILE-ERROR" "FILE-ERROR-PATHNAME"
                    "DO-SYMBOLS" "DO-EXTERNAL-SYMBOLS" "DELETE-PACKAGE"
                    "PACKAGE-USE-LIST" "PACKAGE-USED-BY-LIST" "USE-PACKAGE" "UNUSE-PACKAGE"
                    "LIST-ALL-PACKAGES" "PACKAGE" "PACKAGEP" "PACKAGE-NAME" "PACKAGE-NICKNAMES" "*PACKAGE*"
                    "APPLY" "FIND-PACKAGE" "FIND-SYMBOL" "INTERN" "MAKE-SYMBOL" "SYMBOL-NAME" "KEYWORDP" "SYMBOL-PACKAGE"))
      (export (intern name cl) cl))
    (define-package w "EGCL-PRIM"
                    :exports '("SINGLE-BITS" "BITS-SINGLE" "WORDS-DOUBLE" "DOUBLE-LOW" "DOUBLE-HIGH" "INSTALL-CODE" "ADLER32-BLOCK" "COPY-OCTETS" "U16LE" "PINNED-SYMBOL-INDEX"))
    (define-package w "EGCL" :interns '("%EXIT" "%SAVE-IMAGE" "*COMPILATION-UNIT*"))
    (define-package w "EGCL-EXT" :exports '("SAVE-LISP-AND-DIE" "*INIT-HOOKS*" "RAW-COMMAND-LINE-ARGUMENTS" "RUN-PROGRAM" "GETENV" "SETENV" "UNSETENV" "GETCWD" "CHDIR" "DELETE-DIRECTORY"))
    (define-package w "EGCL-CLTL2"
                    :exports '("VARIABLE-INFORMATION" "FUNCTION-INFORMATION"
                               "DECLARATION-INFORMATION" "AUGMENT-ENVIRONMENT"
                               "DEFINE-DECLARATION" "PARSE-MACRO" "ENCLOSE"))
    (define-package w "COMMON-LISP-USER" :nicknames '("CL-USER") :use '("CL"))
    (select-package w "CL-USER")
    w))
