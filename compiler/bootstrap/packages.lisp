;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun public-package-name (w package)
  (let ((name (gethash package (world-names w))))
    (when (and name (eq package (gethash name (world-packages w)))) name)))

(defun deleted-target-package-p (w pkg)
  (multiple-value-bind (name known) (gethash pkg (world-names w))
    (and known (null name))))

(defun target-find-package (w designator)
  (if (packagep designator)
      (and (or (public-package-name w designator) (deleted-target-package-p w designator)) designator)
      (values (source-package w (string designator)))))

(defun required-target-package (w name)
  ;; KEYWORD cannot be renamed or deleted. Its identity is enough
  ;; to validate the package, but names still need a world lookup.
  (when (and name (eq name (world-keyword-package w)))
    (return-from required-target-package name))
  ;; An object must still belong to this world. TARGET-FIND-PACKAGE
  ;; also accepts deleted objects, so check the live mapping directly.
  (let ((pkg (if (packagep name) name (source-package w (string name)))))
    (unless (and pkg (public-package-name w pkg)) (error 'package-error :package name))
    pkg))

(defun find-in-target-package (w name pkg)
  ;; PKG has already been resolved and checked for this lookup.
  ;; SBCL's keyword package contains unrelated host and compiler names.
  (when (eq pkg (world-keyword-package w))
    (let ((known (gethash name (world-keywords w))))
      (unless known (return-from find-in-target-package (values nil nil)))
      ;; Only the resident world can rely on the original external
      ;; entries. A package edit can detach a registered symbol, replace
      ;; it or change its status without updating this world.
      #+egcl
      (when (and (world-resident w)
                 (egcl-prim::library-helper "%ORIGINAL-KEYWORDS-P" pkg))
        (return-from find-in-target-package (values known :external)))))
  (find-symbol name pkg))

(defun target-find-symbol (w name package)
  (find-in-target-package w name (required-target-package w package)))

(defun target-intern (w name package)
  (check-type name string)
  (let ((pkg (required-target-package w package)))
    (multiple-value-bind (symbol status) (find-in-target-package w name pkg)
      (if status (values symbol status)
          (values (target-symbol w (public-package-name w pkg) (copy-seq name) t) nil)))))

(defun target-nicknames (w pkg)
  (let ((name (public-package-name w pkg)))
    (sort (loop for key being the hash-keys of (world-packages w) using (hash-value p)
                when (and (eq p pkg) (not (equal key name))) collect key)
          #'string<)))

(defun public-package-names (w)
  (sort (loop for name being the hash-keys of (world-packages w) using (hash-value pkg)
              when (equal name (public-package-name w pkg)) collect name)
        #'string<))

(defun target-package-symbols (w designator external &optional present)
  (let ((pkg (required-target-package w designator)) (items nil))
    ;; The resident package library already returns a snapshot
    ;; with duplicates and shadowed names removed. KEYWORD must still
    ;; enumerate only the names registered in this world.
    #+egcl
    (when (and (world-resident w) (not (eq pkg (world-keyword-package w))))
      (return-from target-package-symbols
        (egcl-prim::library-helper "%PACKAGE-SYMBOLS" pkg external present)))
    (if (eq pkg (find-package :keyword))
        (maphash (lambda (name sym) (declare (ignore name)) (push sym items))
                 (world-keywords w))
        (do-symbols (sym pkg)
          (when (or (not (or external present))
                    (let ((status (nth-value 1 (find-symbol (symbol-name sym) pkg))))
                      (if external (eq status :external) (not (eq status :inherited)))))
            (push sym items))))
    (sort (delete-duplicates items :test #'eq) #'string< :key #'symbol-name)))

(defun target-package-entries (w pkg internal external inherited result)
  ;; As for TARGET-PACKAGE-SYMBOLS, KEYWORD has a world-specific view.
  #+egcl
  (when (and (world-resident w) (not (eq pkg (world-keyword-package w))))
    (return-from target-package-entries
      (egcl-prim::library-helper "%ITERATOR-ENTRIES" pkg internal external inherited result)))
  (dolist (sym (target-package-symbols w pkg nil) result)
    (multiple-value-bind (found status) (find-in-target-package w (symbol-name sym) pkg)
      (when (and (eq sym found)
                 (case status (:internal internal) (:external external) (:inherited inherited)))
        (setf result (list* sym status pkg result))))))

(defun rename-target-package (w designator name &optional nicknames)
  ;; Cross-compiler packages retain private names. In a resident session
  ;; keep the live package and the compiler registry in sync.
  (let* ((pkg (required-target-package w designator))
         (old (public-package-name w pkg))
         (names (mapcar (lambda (x) (copy-seq (string x))) (cons name nicknames))))
    (when (member pkg (list (lookup-package w "CL") (find-package :keyword)))
      (error 'package-error :package pkg))
    (dolist (key names)
      (let ((owner (registered-package w key)))
        (when (and owner (not (eq owner pkg))) (error 'package-error :package pkg))))
    (when (world-resident w) (rename-package pkg (car names) (cdr names)))
    (dolist (key (cons old (target-nicknames w pkg))) (remhash key (world-packages w)))
    (dolist (key names) (setf (gethash key (world-packages w)) pkg))
    (setf (gethash pkg (world-names w)) (car names))
    pkg))

(defun make-target-package (w name &key nicknames use)
  ;; A failed USE-PACKAGE must not leave an anonymous user of a parent.
  (let ((parents
          (loop for designator in use
                for pkg = (target-find-package w designator)
                unless (and pkg (public-package-name w pkg) (not (eq pkg (find-package :keyword))))
                  do (error 'package-error :package designator)
                collect pkg))
        (names (mapcar (lambda (key) (copy-seq (string key))) (cons name nicknames))))
    (let ((existing (registered-package w (car names))))
      (when existing
        (cerror "Return the existing package." 'package-error :package existing)
        (return-from make-target-package existing)))
    (setf names
          (cons (car names)
                (loop for key in (cdr names)
                      for owner = (registered-package w key)
                      if owner do (cerror "Omit the conflicting nickname."
                                          'package-error :package owner)
                      else collect key)))
    (let ((pkg (if (world-resident w)
                   (make-package (car names) :nicknames (cdr names) :use nil)
                   (make-private-package w)))
          (done nil))
      (unwind-protect
           (progn
             ;; Legacy EGCL hosts read an empty list as the package NIL.
             (when parents (use-package parents pkg))
             (setf (gethash pkg (world-names w)) (car names))
             (dolist (key names) (setf (gethash key (world-packages w)) pkg))
             (setf done t)
             pkg)
        (unless done (delete-package pkg))))))

(defun delete-target-package (w designator)
  (when (deleted-target-package-p w designator) (return-from delete-target-package nil))
  (unless (target-find-package w designator)
    (cerror "Ignore the missing package." 'package-error :package designator)
    (return-from delete-target-package nil))
  (let* ((pkg (required-target-package w designator))
         (name (public-package-name w pkg))
         (aliases (target-nicknames w pkg)))
    (when (member pkg (list (lookup-package w "CL") (find-package :keyword)))
      (error 'package-error :package pkg))
    (when (package-used-by-list pkg)
      (cerror "Remove the package from its users and delete it." 'package-error :package pkg)
      (dolist (user (package-used-by-list pkg)) (unuse-package pkg user)))
    ;; DELETE-PACKAGE disconnects the use list before detaching symbols.
    ;; Uninterning shadows first could expose conflicting inherited names.
    (delete-package pkg)
    (unless (world-resident w)
      (remhash pkg (world-locals w))
      (maphash (lambda (owner bindings)
                 (setf (gethash owner (world-locals w)) (remove pkg bindings :key #'cdr)))
               (world-locals w)))
    (dolist (key (cons name aliases)) (remhash key (world-packages w)))
    (setf (gethash pkg (world-names w)) nil)
    t))

(defun target-documentation-key (object kind)
  (cons object (if (and (eq kind t) (functionp object)) 'function kind)))

(defun store-target-documentation (w object kind value)
  #+egcl
  (when (and (world-resident w) (eq kind 'function))
    (return-from store-target-documentation
      (egcl-prim::library-helper "%STORE-DOCUMENTATION" object kind value)))
  (check-type value (or string null))
  (let ((key (target-documentation-key object kind)))
    (if value (setf (gethash key (world-documentation w)) value)
        (remhash key (world-documentation w))))
  value)

(defun helper-designator (s fn)
  (if (symbolp fn) (or (gethash fn (session-helpers s)) fn) fn))

(defun resolve-helper-keywords (s options)
  (loop for tail on options by #'cddr
        when (and (cdr tail) (member (car tail) '(:key :test :test-not)) (cadr tail))
          do (setf (cadr tail) (helper-designator s (cadr tail))))
  options)

(defun designated-helper (s name fn)
  ;; Only function positions accept designators. In particular LIST in
  ;; (MERGE 'LIST ...) and symbols used as SUBST data must stay symbols.
  (let* ((variadic (member name '("MAPCAN" "MAPCON" "MAPL" "MAPLIST"
                                  "NOTANY" "NOTEVERY" "COMPLEMENT") :test #'equal))
         (mergep (equal name "MERGE"))
         (secondp (member name '("SUBST-IF" "SUBST-IF-NOT" "NSUBST-IF" "NSUBST-IF-NOT"
                                 "NSUBSTITUTE-IF" "NSUBSTITUTE-IF-NOT") :test #'equal))
         (position (cond (mergep 3) (secondp 1)
                         ((or variadic
                              (member name '("ASSOC-IF" "ASSOC-IF-NOT" "RASSOC-IF"
                                             "RASSOC-IF-NOT" "MEMBER-IF-NOT" "FIND-IF-NOT"
                                             "POSITION-IF-NOT" "COUNT-IF-NOT" "DELETE-IF"
                                             "DELETE-IF-NOT") :test #'equal)) 0)))
         (required (cond (mergep 4)
                         ((or secondp (member name '("SUBST" "NSUBST" "NSUBSTITUTE")
                                              :test #'equal)) 3)
                         (t 2))))
    ;; When both required arguments are data, a plain two-argument
    ;; call needs neither a rest list nor a mutable copy for translation.
    (if (and (not position) (= required 2))
        (lambda (a b &rest options)
          (if options
              (apply fn a b (resolve-helper-keywords s (copy-list options)))
              (funcall fn a b)))
        (lambda (&rest args)
          (let ((copy (copy-list args)))
            (when (and position (nthcdr position copy))
              (setf (car (nthcdr position copy)) (helper-designator s (nth position copy))))
            (unless variadic
              (resolve-helper-keywords s (nthcdr required copy)))
            (apply fn copy))))))

(defun install-predicate-helpers (register)
  ;; Direct tests are open coded. Higher-order calls and FDEFINITION
  ;; also need ordinary function objects for the same predicates.
  (funcall register "CONSP" #'consp)
  (funcall register "LISTP" #'listp)
  (funcall register "SIMPLE-VECTOR-P" #'simple-vector-p)
  (funcall register "NULL" #'null)
  (funcall register "STRINGP" #'stringp)
  (funcall register "SIMPLE-STRING-P" #'simple-string-p)
  (funcall register "CHARACTERP" #'characterp)
  (funcall register "SYMBOLP" #'symbolp)
  (funcall register "BIT-VECTOR-P" #'bit-vector-p)
  (funcall register "SIMPLE-BIT-VECTOR-P" #'simple-bit-vector-p)
  (funcall register "FUNCTIONP" #'functionp))

(defun install-list-helpers (s register)
  (funcall register "ACONS" #'acons)
  (funcall register "PAIRLIS" #'pairlis)
  (funcall register "COPY-TREE" #'copy-tree)
  (funcall register "COPY-LIST" #'copy-list)
  (funcall register "MAKE-LIST" #'make-list)
  (funcall register "BUTLAST" #'butlast)
  (funcall register "LAST" #'last)
  (funcall register "LDIFF" #'ldiff)
  (funcall register "LIST-LENGTH" #'list-length)
  (funcall register "NRECONC" #'nreconc)
  (funcall register "REVERSE" #'reverse)
  (funcall register "NREVERSE" #'nreverse)
  (funcall register "MEMBER-IF"
           (lambda (fn items &key key)
             (member-if (helper-designator s fn) items :key (helper-designator s key))))
  (funcall register "MAPC"
           (lambda (fn first &rest more)
             (apply #'mapc (helper-designator s fn) first more)))
  (funcall register "MAP-INTO"
           (lambda (dest fn &rest sources)
             (apply #'map-into dest (helper-designator s fn) sources))))

(defun install-numeric-helpers (register)
  (funcall register "INTEGERP" #'integerp)
  (funcall register "ABS" #'abs)
  (funcall register "GCD" #'gcd)
  (funcall register "INTEGER-LENGTH" #'integer-length)
  (funcall register "MINUSP" #'minusp)
  (funcall register "ZEROP" #'zerop)
  (funcall register "BYTE" #'byte)
  (funcall register "LOGAND" #'logand)
  (funcall register "LOGIOR" #'logior)
  (funcall register "LOGXOR" #'logxor)
  (funcall register "LOGANDC2" #'logandc2)
  (funcall register "ASH" #'ash)
  (funcall register "EXPT" #'expt)
  (funcall register "CEILING" #'ceiling)
  (funcall register "MAX" #'max)
  (funcall register "MOD" #'mod)
  (funcall register "MIN" #'min)
  (funcall register "LOGNOT" #'lognot)
  (funcall register "LOGBITP" #'logbitp)
  (funcall register "LDB" #'ldb)
  (funcall register "/=" #'/=)
  (funcall register "1+" #'1+)
  (funcall register "1-" #'1-)
  (funcall register "NUMERATOR" #'numerator)
  (funcall register "DENOMINATOR" #'denominator)
  (funcall register "COMPLEX" #'complex)
  (funcall register "COMPLEXP" #'complexp)
  (funcall register "REALPART" #'realpart)
  (funcall register "IMAGPART" #'imagpart))

(defun install-scan-helpers (s register)
  ;; Dynamic predicates bypass TRANSFORM-SCAN. Resolve their names in
  ;; the current compilation session before entering the sequence library.
  (flet ((predicate-scan (fn)
           (lambda (predicate sequence &rest options)
             (apply fn (helper-designator s predicate) sequence options))))
    (flet ((replacement (fn)
             (lambda (new predicate sequence &rest options)
               (apply fn new (helper-designator s predicate) sequence options))))
      (funcall register "SUBSTITUTE-IF" (replacement #'substitute-if))
      (funcall register "SUBSTITUTE-IF-NOT" (replacement #'substitute-if-not)))
    (funcall register "COUNT" #'count)
    (funcall register "FIND" #'find)
    (funcall register "POSITION" #'position)
    (funcall register "COUNT-IF" (predicate-scan #'count-if))
    (funcall register "FIND-IF" (predicate-scan #'find-if))
    (funcall register "POSITION-IF" (predicate-scan #'position-if))))

(defun private-helper-groups (w)
  (list (cons (world-package-library w) '("%READTABLE-BASE-CHAR-PREFERENCE"
                                        "%MAP-READTABLE-MACRO-CHARACTERS" "%PUBLISH-FUNCTION" "%PUBLISH-MACRO" "%PUBLISH-SYMBOL-MACRO" "%PROGV-BINDINGS" "%PROGV-NAMES" "%BROADCAST-STREAM-P" "%CONCATENATED-STREAM-P"
                                        "%TWO-WAY-STREAM-P" "%SYNONYM-STREAM-P" "%PUTPROP" "%PUTF" "%SET-PLIST" "%SET-READTABLE-CASE"
                                        "%SET-LOGICAL-PATHNAME-TRANSLATIONS" "%FINISH-COMPILATION-UNIT"))
        ;; EGCL-MOP's library functions (FRONT's LIBRARY-BINDING names them %NAME).
        (cons (world-mop-package w)
              (cons "%NOTE-GENERIC-LAMBDA-LIST"
                    (mapcar (lambda (name) (concatenate 'string "%" name)) *mop-library-functions*)))
        (cons (world-mop-package w) '("%FUNCALLABLE-INSTANCE-FUNCTION" "%SET-FUNCALLABLE-INSTANCE-FUNCTION" "%SET-CLASS-NAME" "%CLASS-INSTANCE-P" "%INSTALL-CONDITION-CONSTRUCTORS" "%DEFINE-CLASS" "%REGISTER-STRUCTURE" "%CLASS-DIRECT-NAMES" "%REGISTER-TYPE" "%REGISTER-GENERIC" "%GENERIC-STATE" "%METHOD-OBJECT" "%WRITE-SLOT" "%WRITE-SLOT-AT" "%SLOT-VALUE-AT" "%SET-FIND-CLASS" "%ENSURE-RECEIVER-PROFILE" "%DISPATCH-ONE" "%DISPATCH-OPTIONAL" "%DISPATCH-TWO" "%DISPATCH" "%CALL-NEXT" "%CALL-NEXT-1" "%CALL-NEXT-2" "%CALL-NEXT-3" "%CALL-NEXT-ARGS" "%MISSING-NEXT-METHOD" "%NOTE-UPDATE-METHODS" "%DEFINE-METHOD-COMBINATION" "%SHORT-COMBINATION" "%GROUP-METHODS" "%EFFECTIVE-ARGUMENTS"))
        (cons (world-input-package w) '("%CLOSE-INPUT" "%INPUT-CURSOR" "%READ-CHAR-FROM" "%PEEK-CHAR-FROM" "%PEEK-NONSPACE-FROM" "%FILE-STREAM-PATHNAME"))
        (cons (world-stream-package w) '("%RUN-PLAN" "%RUN-FRESH-PLAN" "%OPEN-BUFFERED" "%WRITE-STRING-TO" "%WRITE-CHAR-TO" "%FORMAT-ONE" "%MID-LINE" "%SEND" "%CLOSE-OUTPUT" "%OPEN-ON-STRING" "%PP-LOGICAL-BLOCK" "%PP-POP" "%PP-EXHAUSTED-P" "%FORMATTER-RUN"))
        (cons (world-number-package w) '("%PARSE-DECIMAL" "%INTEGER-RANGE" "%BYTE-WIDTH-P" "%NUMBER-EQUAL" "%BINARY-LOGIOR" "%BINARY-LOGXOR" "%BIT-OPERAND"))
        (cons (world-sequence-package w) '("%SET-ELT" "%APPLY-JOIN" "%JOIN-STRING-SLICE" "%SPAN" "%MEMBER-DEFAULT" "%ASSOC-DEFAULT" "%RASSOC-EQ"))
        (cons (world-hash-package w) '("%HASH-TABLE-WEAKNESS" "%PUT" "%TABLE-VALUES" "%TABLE-PAIRS"))
        (cons (world-vector-package w) '("%VECTORP" "%ARRAY-ELEMENT-TYPE" "%UPGRADED-ARRAY-ELEMENT-TYPE" "%TYPED-STORAGE" "%INITIALIZE" "%CHECK-STRING-TYPE"
                                        "%ARRAY-DIMENSIONS" "%ARRAY-DISPLACEMENT" "%DISPLACED" "%ADJUSTABLE-ARRAY-P" "%FILL-POINTER"
                                        "%VECTOR-PUSH" "%VECTOR-PUSH-EXTEND" "%VECTOR-POP" "%BIT" "%SBIT" "%SET-BIT" "%SET-SBIT"
                                        "%SET-FILL" "%WRAP" "%ARRAY-HAS-FILL-POINTER-P"
                                        "%MAKE-MD-ARRAY" "%MD-AREF" "%MD-SET-AREF" "%MD-AREF2" "%MD-SET-AREF2"
                                        "%MD-TOTAL-SIZE" "%MD-ROW-MAJOR-AREF" "%MD-SET-ROW-MAJOR-AREF"))
        (cons (world-condition-package w)
              '("%NEW" "%ARGUMENT" "%MATCH" "%SET-SLOT" "%SLOT-VALUE" "%LIST-TYPE-ERROR" "%SEQUENCE-TYPE-ERROR" "%DECLARED-TYPE-ERROR"
                "%CHARACTER-TYPE-ERROR" "%CODE-TYPE-ERROR" "%SVREF-ERROR" "%AREF-ERROR" "%CHAR-ERROR" "%SCHAR-ERROR"
                "%REAL-ERROR" "%LOGAND-ERROR" "%ADD-ERROR" "%SUB-ERROR" "%PRODUCT-ERROR" "%DIVIDE-ERROR" "%NUMERATOR-ERROR" "%DENOMINATOR-ERROR"
                "%CHECK-TYPE-ERROR" "%HANDLERS" "%RESTARTS" "%ASSOCIATIONS"
                "%NEW-RESTART" "%COERCE-CONDITION" "%CERROR-CONDITION"
                ;; Called from the MOP library.
                "%RESTART-P" "%PROGRAM-ERROR"
                ;; Called at the base of EGCL-PRIM::%CALL-ON-WORKER.
                "%WORKER-CALL"
                ;; A failed %REQUIRE of several conjuncts.
                "%REQUIREMENT-FAILURE"))))

(defun install-library-helper (s)
  (let ((w (session-world s)))
    ;; The compiler source cannot name private packages in the reader.
    ;; Resolve these references in the image being built, before linking.
    (setf (gethash (intern "LIBRARY-HELPER" (lookup-package w "EGCL-PRIM"))
                   (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            (let ((arg (second form)))
              (cond
                ((equal arg "%INSTANCE-LAYOUT")
                 (list (intern arg (world-mop-package w))))
                ((member arg '("%NEW-SYMBOL" "%DOCUMENTATION-TABLE" "%READ-FUNCTION" "%RESERVE-FUNCTION" "%NATIVE-BODY" "%INSTALL-MACRO-QUERY" "%LIVE-TEAM-P" "%INSTALL-ARITY-SIGNALLER"
                               "%FINISH-COMPILATION-UNIT" "%COMPILER-DIAGNOSTIC" "%KNOWN-LAMBDA-LIST" "%ORIGINAL-KEYWORDS-P" "%STORE-DOCUMENTATION"
                               "%GLOBAL-PACKAGE" "%LOCAL-PACKAGE"
                               "%PACKAGE-SYMBOLS" "%ITERATOR-ENTRIES" "%RECORD-FUNCTION-SOURCES" "%OPERATION-SOURCE") :test #'equal)
                 (cons (intern arg (world-package-library w)) (cddr form)))
                ((member arg '("%OWNED-STORAGE" "%APPEND-OCTETS") :test #'equal)
                 (list (standard-name s "FUNCTION") (intern arg (world-vector-package w))))
                ((member arg '("%ARRAY-ELEMENT-TYPE" "%MD-TOTAL-SIZE" "%MD-ROW-MAJOR-AREF"
                               "%MD-SET-ROW-MAJOR-AREF") :test #'equal)
                 (list (standard-name s "FUNCTION") (intern arg (world-vector-package w))))
                ((member arg '("%FILL-LITERAL-TABLE" "%COPY-COMPILER-TABLE" "%NAMED-HELPER" "%DESIGNATOR-RESOLVER" "%FORWARD-DESIGNATORS") :test #'equal)
                 (list (standard-name s "FUNCTION") (intern arg (world-hash-package w))))
                ((member arg '("%REPORT" "%WITH-REPORT" "%READER-PACKAGE-ERROR" "%PROGRAM-ERROR") :test #'equal)
                 (list (standard-name s "FUNCTION") (condition-symbol s arg)))
                ((member arg '("%RESIDENT-VALUE" "%USER-READER-MACRO" "%USER-TERMINATOR-P"
                               "%STANDARD-REDEFINED-P") :test #'equal)
                 (list (standard-name s "FUNCTION") (intern arg (world-package-library w))))
                ((member arg '("%UNBOUND" "*HANDLERS*" "*RESTARTS*" "*ASSOCIATIONS*") :test #'equal)
                 (list (standard-name s "QUOTE") (condition-symbol s arg)))
                (t
                 (cons (standard-name s "PROGN")
                       (loop for group in (private-helper-groups w) append
                         (loop for name in (cdr group) collect
                           (list arg name (list (standard-name s "FUNCTION")
                                                (intern name (car group))))))))))))))

;;; Stage zero builds host closures around target package state.
#+(or sbcl egcl-host)
(defun install-package-helpers (s)
  (let ((w (session-world s)))
    (proclaim `(special ,(standard-name s "*PACKAGE*")))
    ;; Isolate the target reader and printer from host dynamic bindings.
    ;; The cross driver reads its own script from stdin. Target code
    ;; can rebind its streams without consuming the compiler protocol.
    (let* ((input (make-string-input-stream ""))
           (terminal (make-two-way-stream input *standard-output*))
           (terminal-name (standard-name s "*TERMINAL-IO*")))
      (dolist (setting (append *initial-special-defaults*
                        (list (list "*READTABLE*" (copy-readtable nil))
                           (list "*RANDOM-STATE*" (make-random-state t))
                           (list "*READ-DEFAULT-FLOAT-FORMAT*" (standard-name s "SINGLE-FLOAT"))
                           (list "*MACROEXPAND-HOOK*" (standard-name s "FUNCALL"))
                           (list "*PRINT-PPRINT-DISPATCH*" (make-hash-table))
                           (list "*READ-EVAL*" *read-eval*)
                           (list "*STANDARD-INPUT*" input)
                           (list "*TERMINAL-IO*" terminal)
                           (list "*QUERY-IO*" (make-synonym-stream terminal-name))
                           (list "*DEBUG-IO*" (make-synonym-stream terminal-name))
                           (list "*TRACE-OUTPUT*" *standard-output*)
                           (list "*STANDARD-OUTPUT*" *standard-output*)
                           (list "*ERROR-OUTPUT*" *error-output*)
                           '("*PRINT-ESCAPE*" t) '("*PRINT-READABLY*" nil))))
        (let ((flag (standard-name s (first setting))))
          (assert (eq (symbol-package flag) (lookup-package w "CL")))
          (proclaim `(special ,flag))
          (pushnew flag (session-special-names s))
          (setf (gethash flag (session-compile-values s)) (second setting)))))
    (flet ((helper (name fn) (setf (gethash (standard-name s name) (session-helpers s)) fn)))
      (flet ((cell (name)
               (check-type name symbol)
               (cond ((or (null name) (eq name t) (keywordp name)) (values name t))
                     ((eq name (standard-name s "*PACKAGE*")) (values (symbol-value name) t))
                     ((eq name (standard-name s "*FEATURES*")) (values (world-features w) t))
                     ((host-binding-name s name)
                      (let ((key (host-binding-name s name)))
                        (if (boundp key) (values (symbol-value key) t) (values nil nil))))
                     (t (gethash name (session-constants s))))))
        (helper "SET" (lambda (name value)
                        (let ((key (host-binding-name s name)))
                          (unless key (error "No compile-time binding for ~S" name))
                          (set key value))))
        (helper "MAKUNBOUND" (lambda (name)
                                (let ((key (host-binding-name s name)))
                                  (unless key (error "No compile-time binding for ~S" name))
                                  (makunbound key)
                                  name)))
        (helper "BOUNDP" (lambda (name) (nth-value 1 (cell name))))
        (helper "SYMBOL-VALUE" (lambda (name)
                                 (multiple-value-bind (value present) (cell name)
                                   (unless present (error 'unbound-variable :name name))
                                   value))))
      ;; Even shared syntax symbols and keywords have target-local properties.
      (let ((table (world-plists w)))
        (flet ((plist (symbol) (check-type symbol symbol) (gethash symbol table)))
          (helper "SYMBOL-PLIST" (lambda (symbol) (values (plist symbol))))
          (helper "GET" (lambda (symbol key &optional default)
                          (getf (plist symbol) key default)))
          (helper "REMPROP" (lambda (symbol key)
                              (check-type symbol symbol)
                              (remf (gethash symbol table) key)))))
      (helper "APPLY" (lambda (fn &rest args)
                        (apply #'apply (or (gethash fn (session-helpers s)) fn) args)))
      (let ((input (standard-name s "*STANDARD-INPUT*"))
            (output (standard-name s "*STANDARD-OUTPUT*")))
        (flet ((reader (name fn)
                 (helper name (lambda (&rest args)
                                (let ((*standard-input* (symbol-value input))
                                      (*terminal-io* (symbol-value (standard-name s "*TERMINAL-IO*"))))
                                  (apply fn args)))))
               (writer (name fn)
                 (helper name (lambda (&rest args)
                                (let ((*standard-output* (symbol-value output))
                                      (*terminal-io* (symbol-value (standard-name s "*TERMINAL-IO*"))))
                                  (apply fn args))))))
          (reader "PEEK-CHAR" #'peek-char)
          (reader "READ-CHAR" #'read-char)
          (reader "READ-LINE" #'read-line)
          (writer "FORMAT" #'format)
          (writer "PRINC" #'princ)
          (writer "WRITE-SEQUENCE" #'write-sequence)
          (writer "FRESH-LINE" #'fresh-line)
          (writer "TERPRI" #'terpri)
          (writer "WRITE-CHAR" #'write-char)
          (writer "WRITE-LINE" #'write-line)
          (writer "WRITE-BYTE" #'write-byte)
          (writer "WRITE-STRING" #'write-string)))
      ;; Keep module declarations in the target dynamic binding.
      (helper "PROVIDE"
              (lambda (module)
                (let ((modules (standard-name s "*MODULES*")))
                  (pushnew (string module) (symbol-value modules) :test #'string=))
                t))
      (helper "GETF" #'getf)
      (helper "IDENTITY" #'identity)
      (install-predicate-helpers #'helper)
      (install-list-helpers s #'helper)
      (install-numeric-helpers #'helper)
      (install-scan-helpers s #'helper)
      ;; Library table functions share host semantics at compile time.
      (dolist (name (library-helper-names))
        (let ((sym (find-symbol name "COMMON-LISP")))
          (when (and sym (fboundp sym)) (helper name (symbol-function sym)))))
      ;; Resolve symbol designators among higher-order arguments.
      (dolist (name (library-helper-names t))
        (let ((sym (find-symbol name "COMMON-LISP")))
          (when (and sym (fboundp sym))
            (helper name (designated-helper s name (symbol-function sym))))))
      (helper "REDUCE" #'reduce)
      (helper "SUBSTITUTE" #'substitute)
      (helper "READ-FROM-STRING"
              (lambda (text &optional (errorp t) value &key (start 0) end preserve-whitespace)
                (let ((*readtable* (symbol-value (standard-name s "*READTABLE*")))
                      (*read-base* (symbol-value (standard-name s "*READ-BASE*")))
                      (*read-eval* (symbol-value (standard-name s "*READ-EVAL*"))))
                  (let ((current (world-current w)))
                    (unwind-protect
                         (progn
                           (setf (world-current w) (symbol-value (standard-name s "*PACKAGE*")))
                           (read-text w text errorp value start end preserve-whitespace
                                      (symbol-value (standard-name s "*READ-SUPPRESS*"))))
                      (setf (world-current w) current))))))
      (helper "COPY-READTABLE"
              (lambda (&optional (from (symbol-value (standard-name s "*READTABLE*"))) to)
                (copy-readtable from to)))
      (helper "READTABLEP" #'readtablep)
      (helper "READTABLE-CASE" #'readtable-case)
      (helper "CHAR=" #'char=)
      (helper "STRING=" #'string=)
      (helper "CONSTANTLY" #'constantly)
      (helper "SEARCH" #'search)
      (helper "LENGTH" #'length)
      (helper "MAKE-ARRAY"
              (lambda (dimensions &rest options &key element-type &allow-other-keys)
                (dolist (type '(character base-char standard-char extended-char bit))
                  (when (eq element-type (standard-name s (symbol-name type)))
                    (setf (getf options :element-type) type)))
                (apply #'make-array dimensions options)))
      (helper "MAKE-STRING-OUTPUT-STREAM" #'make-string-output-stream)
      (helper "GET-OUTPUT-STREAM-STRING" #'get-output-stream-string)
      (helper "MAKE-STRING-INPUT-STREAM" #'make-string-input-stream)
      (helper "FILE-POSITION" #'file-position)
      (helper "READ-SEQUENCE" #'read-sequence)
      (helper "CLOSE" #'close)
      (helper "MAKE-CONCATENATED-STREAM" #'make-concatenated-stream)
      (helper "CONCATENATED-STREAM-STREAMS" #'concatenated-stream-streams)
      (helper "MAKE-BROADCAST-STREAM" #'make-broadcast-stream)
      (helper "BROADCAST-STREAM-STREAMS" #'broadcast-stream-streams)
      (helper "OPEN-STREAM-P" #'open-stream-p)
      (helper "FINISH-OUTPUT" #'finish-output)
      (helper "FORCE-OUTPUT" #'force-output)
      (helper "MAKE-TWO-WAY-STREAM" #'make-two-way-stream)
      (helper "TWO-WAY-STREAM-INPUT-STREAM" #'two-way-stream-input-stream)
      (helper "TWO-WAY-STREAM-OUTPUT-STREAM" #'two-way-stream-output-stream)
      (helper "MAKE-SYNONYM-STREAM" #'make-synonym-stream)
      (helper "SYNONYM-STREAM-SYMBOL" #'synonym-stream-symbol)
      (helper "INPUT-STREAM-P" #'input-stream-p)
      (helper "OUTPUT-STREAM-P" #'output-stream-p)
      (helper "STREAMP" #'streamp)
      (helper "FILL-POINTER" #'fill-pointer)
      (helper "STREAM-ERROR-STREAM" #'stream-error-stream)
      (helper "STRING-EQUAL" #'%string-equal)
      (helper "STRING-UPCASE" #'%string-upcase)
      (helper "STRING-TRIM" #'string-trim)
      (helper "STRING-LEFT-TRIM" #'string-left-trim)
      (helper "STRING-RIGHT-TRIM" #'string-right-trim)
      (helper "STRING-DOWNCASE" #'%string-downcase)
      (helper "CHAR-DOWNCASE" #'%char-downcase)
      (helper "CHAR-UPCASE" #'%char-upcase)
      (helper "STRING<" #'string<)
      (helper "STRING" #'string)
      (helper "MAKE-HASH-TABLE" #'make-hash-table)
      (helper "GETHASH" #'gethash)
      (helper "MUFFLE-WARNING" #'muffle-warning)
      (helper "WARN"
              (lambda (datum &rest args)
                (if (symbolp datum)
                    (let* ((plan (or (cdr (assoc datum (session-compile-conditions s)))
                                     (cdr (assoc datum (world-condition-plans w)))))
                           (classes (and plan (condition-plan-precedence plan))))
                      (unless (and (member (standard-name s "WARNING") classes)
                                   (member (standard-name s "SIMPLE-CONDITION") classes))
                        (error "Unsupported bootstrap warning class ~S" datum))
                      (apply #'warn 'simple-warning args))
                    (apply #'warn datum args))))
      (helper "STORE-VALUE" #'store-value)
      (helper "ARITHMETIC-ERROR-OPERATION" #'arithmetic-error-operation)
      (helper "ARITHMETIC-ERROR-OPERANDS" #'arithmetic-error-operands)
      (helper "TYPE-ERROR-DATUM" #'type-error-datum)
      (helper "TYPE-ERROR-EXPECTED-TYPE" #'type-error-expected-type)
      (helper "MAPHASH" (lambda (fn table)
                          (maphash (or (gethash fn (session-helpers s)) fn) table)))
      (helper "REMHASH" #'remhash)
      (helper "CLRHASH" #'clrhash)
      (helper "HASH-TABLE-COUNT" #'hash-table-count)
      (helper "HASH-TABLE-SIZE" #'hash-table-size)
      (helper "HASH-TABLE-P" #'hash-table-p)
      (helper "ELT" #'elt)
      (helper "SUBSEQ" #'subseq)
      (helper "REPLACE" #'replace)
      (helper "AREF" #'aref)
      (helper "ROW-MAJOR-AREF" #'row-major-aref)
      (helper "SVREF" #'svref)
      (helper "SCHAR" #'schar)
      (helper "ARRAY-DIMENSIONS" #'array-dimensions)
      (helper "ARRAY-DISPLACEMENT" #'array-displacement)
      (helper "ARRAY-TOTAL-SIZE" #'array-total-size)
      (helper "CHAR" #'char)
      (setf (gethash (list (standard-name s "SETF") (standard-name s "CHAR"))
                     (session-helpers s))
            (lambda (value string index) (setf (char string index) value)))
      (helper "CODE-CHAR" (lambda (n)
                            (unless (<= #xd800 n #xdfff) (code-char n))))
      (helper "CHAR-CODE" #'char-code)
      (helper "VECTOR" #'vector)
      (helper "VECTORP" #'vectorp)
      (helper "BIT" #'bit)
      (helper "SBIT" #'sbit)
      (helper "COPY-SEQ" #'copy-seq)
      (helper "SVREF" #'svref)
      (helper "ENDP" #'endp)
      (helper "MEMBER" #'member)
      ;; Quoted target names bypass the lexical wrappers in COMPILE-HELPER.
      (labels ((callback (fn) (or (gethash fn (session-helpers s)) fn))
               (sequence-kind (kind)
                 (cond ((member kind '(nil list simple-vector)) kind)
                       ((eq kind (standard-name s "STRING")) 'string)
                       ((eq kind (standard-name s "VECTOR")) 'vector)
                       (t (error "Unsupported bootstrap sequence type ~S" kind))))
               (options (args)
                 (loop for (key value) on args by #'cddr
                       append (list key (if (member key '(:test :test-not :key))
                                            (callback value) value)))))
        (helper "COERCE" (lambda (seq kind) (coerce seq (sequence-kind kind))))
        (helper "ADJOIN" (lambda (item list &rest args)
                           (apply #'adjoin item list (options args))))
        (helper "STABLE-SORT" (lambda (seq predicate &rest args)
                                (apply #'stable-sort seq (callback predicate) (options args))))
        (helper "SORT" (lambda (seq predicate &rest args)
                         (apply #'sort seq (callback predicate) (options args))))
        (helper "SOME" (lambda (fn first &rest more)
                         (apply #'some (callback fn) first more)))
        (helper "EVERY" (lambda (fn first &rest more)
                          (apply #'every (callback fn) first more)))
        (helper "MAP" (lambda (kind fn seq &rest more)
                        (apply #'map (sequence-kind kind)
                               (callback fn) seq more)))
        (helper "MAPCAR" (lambda (fn first &rest more)
                           (apply #'mapcar (callback fn) first more)))
        (helper "REMOVE-IF" (lambda (fn seq &rest args)
                              (apply #'remove-if (callback fn) seq (options args))))
        (helper "REMOVE-IF-NOT" (lambda (fn seq &rest args)
                                  (apply #'remove-if-not (callback fn) seq (options args))))
        (helper "MAKE-SEQUENCE" (lambda (kind size &rest args)
                                  (apply #'make-sequence (sequence-kind kind) size args)))
        (helper "INTERSECTION" (lambda (a b &rest args)
                                 (apply #'intersection a b (options args))))
        (helper "SET-EXCLUSIVE-OR" (lambda (a b &rest args)
                                     (apply #'set-exclusive-or a b (options args))))
        (helper "DELETE-DUPLICATES" (lambda (seq &rest args)
                                      (apply #'delete-duplicates seq (options args))))
        (helper "SET-DIFFERENCE" (lambda (a b &rest args)
                                   (apply #'set-difference a b (options args))))
        (helper "REMOVE" (lambda (item seq &rest args)
                           (apply #'remove item seq (options args))))
        (helper "REMOVE-DUPLICATES" (lambda (seq &rest args)
                                      (apply #'remove-duplicates seq (options args)))))
      (helper "COPY-SYMBOL" (lambda (symbol &optional properties)
                              (when properties (error "Cannot copy host symbol bindings"))
                              (copy-symbol symbol)))
      (install-registry-helpers w #'helper))))

(defun registry-default-package (w)
  ;; A running program can dynamically bind *PACKAGE* independently
  ;; of the compiler's reader. Cross compilation uses the target world.
  (if (world-resident w) *package* (world-current w)))

(defun install-registry-helpers (w register)
  (flet ((helper (name fn) (funcall register name fn)))
    (helper "INTERN" (lambda (name &optional (pkg (registry-default-package w)))
                       (target-intern w name pkg)))
    ;; Hidden compiler packages also use the target CL package.
    ;; Never expose them or pass unresolved designators to SBCL.
    (dolist (op '(package-use-list package-used-by-list))
      (let ((fn op))
        (helper (symbol-name fn)
                (lambda (designator)
                  (unless (deleted-target-package-p w designator)
                    (sort (loop for pkg in (funcall fn (required-target-package w designator))
                                when (public-package-name w pkg) collect pkg)
                          #'string< :key (lambda (pkg) (public-package-name w pkg))))))))
    (helper "PACKAGE-SHADOWING-SYMBOLS"
            (lambda (pkg) (package-shadowing-symbols (required-target-package w pkg))))
    (dolist (op '(export unexport import shadow shadowing-import unintern use-package unuse-package))
      (let ((fn op))
        (helper (symbol-name fn)
                (lambda (arg &optional (designator (registry-default-package w)))
                  (let ((pkg (required-target-package w designator)))
                    (when (member pkg (list (lookup-package w "CL") (find-package :keyword)))
                      (error "Cannot mutate a bootstrap standard package"))
                    (when (member fn '(use-package unuse-package))
                      (setf arg (loop for name in (if (listp arg) arg (list arg))
                                      for parent = (required-target-package w name)
                                      do (when (eq parent (find-package :keyword))
                                           (error "Cannot use the host keyword package"))
                                      collect parent)))
                    ;; Except for UNINTERN, NIL designates the empty
                    ;; list and changes nothing. Legacy EGCL hosts
                    ;; read it as a name.
                    (if (or arg (eq fn 'unintern)) (funcall fn arg pkg) t))))))
    (helper "MAKE-SYMBOL" #'make-symbol)
    (helper "SYMBOL-NAME" #'symbol-name)
    (helper "KEYWORDP" #'keywordp)
    (helper "LIST-ALL-PACKAGES"
            (lambda () (mapcar (lambda (name) (lookup-package w name)) (public-package-names w))))
    (helper "FIND-PACKAGE" (lambda (name) (target-find-package w name)))
    (helper "DOCUMENTATION"
            (lambda (object kind)
              (values (gethash (target-documentation-key object kind) (world-documentation w)))))
    (helper "MAKE-PACKAGE" (lambda (name &rest args) (apply #'make-target-package w name args)))
    (helper "RENAME-PACKAGE" (lambda (x name &optional aliases)
                               (rename-target-package w x name aliases)))
    (helper "DELETE-PACKAGE" (lambda (x) (delete-target-package w x)))
    (helper "PACKAGEP" (lambda (x) (and (packagep x) (target-find-package w x) t)))
    (helper "PACKAGE-NAME" (lambda (x)
                             (unless (deleted-target-package-p w x)
                               (public-package-name w (required-target-package w x)))))
    (helper "PACKAGE-NICKNAMES" (lambda (x) (target-nicknames w (required-target-package w x))))
    (helper "FIND-SYMBOL" (lambda (name &optional (pkg (registry-default-package w)))
                            (target-find-symbol w name pkg)))
    (helper "SYMBOL-PACKAGE" (lambda (symbol)
                               (let ((name (symbol-home w symbol)))
                                 (and name (target-find-package w name)))))))

(defun package-descriptors (w)
  ;; Serialize target names only. Sort every unordered source, including
  ;; intern tables, so host hash iteration cannot affect literal indices.
  (let ((table (world-packages w)))
    (loop for name in (public-package-names w)
          for pkg = (gethash name table) collect
            (let ((uses (loop for p in (package-use-list pkg) collect (public-package-name w p)))
                  (shadows (sort (copy-list (package-shadowing-symbols pkg)) #'string<
                                 :key #'symbol-name))
                  (entries nil))
              (if (eq pkg (find-package :keyword))
                  (maphash (lambda (key symbol) (push (list* key t :external symbol) entries))
                           (world-keywords w))
                  (do-symbols (symbol pkg)
                    (let* ((key (symbol-name symbol)) (status (nth-value 1 (find-symbol key pkg))))
                      (unless (eq status :inherited)
                        (push (list* key (equal name (symbol-home w symbol)) status symbol) entries)))))
              (list name (target-nicknames w pkg) (sort uses #'string<)
                    (sort entries #'string< :key #'car) shadows
                    (gethash (cons pkg t) (world-documentation w)))))))

(defun reader-library-source (adapter source)
  ;; The compiler and public reader use different package registries.
  ;; Keep tokenization, dispatch and graph resolution identical.
  (concatenate 'string adapter (subseq source (search ";;; Shared reader" source))))

(defun standard-stream-bindings (s)
  (let* ((w (session-world s))
         (open (intern "%OPEN" (world-stream-package w))))
    (list (list (standard-name s "*STANDARD-INPUT*")
                (list (intern "%STANDARD-INPUT" (world-input-package w))))
          (list (standard-name s "*STANDARD-OUTPUT*") (list open :stdout))
          (list (standard-name s "*ERROR-OUTPUT*") (list open :stderr))
          (list (standard-name s "*TERMINAL-IO*")
                (list (intern "%MAKE-TWO-WAY-STREAM" (world-package-library w))
                      (standard-name s "*STANDARD-INPUT*") (standard-name s "*STANDARD-OUTPUT*")))
          (list (standard-name s "*TRACE-OUTPUT*") (list open :stdout))
          (list (standard-name s "*DEBUG-IO*")
                (list (intern "%MAKE-SYNONYM-STREAM" (world-package-library w))
                      (list 'quote (standard-name s "*TERMINAL-IO*"))))
          (list (standard-name s "*QUERY-IO*")
                (list (intern "%MAKE-SYNONYM-STREAM" (world-package-library w))
                      (list 'quote (standard-name s "*TERMINAL-IO*")))))))

;;; Keep the target symbol values in sync with the compiler's constants.
;;; Sort by name so the image does not depend on hash table traversal.
(defun standard-constant-bindings (s)
  (let ((names nil) (constants (session-constants s)))
    (maphash (lambda (name value)
               (declare (ignore value))
               (when (equal (symbol-home (session-world s) name) "COMMON-LISP")
                 (push name names)))
             constants)
    (loop for name in (sort names #'string< :key #'symbol-name)
          collect (cons name (gethash name constants)))))

(defun package-entry (s entry descriptors current initializers)
  (let* ((pkg (world-package-library (session-world s)))
         (run (intern "%RUN" pkg)) (registry (intern "*REGISTRY*" pkg)) (args (gensym)))
    (install-definition s
      `(,(standard-name s "DEFUN") ,run (&rest ,args)
         (let ((,registry (,(intern "%LOAD" pkg) ',descriptors nil ',(standard-constant-bindings s))))
           (declare (special ,registry))
           (let* (,@(standard-stream-bindings s)
                 (,(standard-name s "*PACKAGE*") (,(standard-name s "FIND-PACKAGE") ,current))
                 (,(standard-name s "*DEFAULT-PATHNAME-DEFAULTS*")
                  (,(intern "%PATHNAME" pkg) (or (,(intern "%GETCWD" pkg)) "")))
                 (,(target-symbol (session-world s) "EGCL-FIBER" "*PINNED-BLOCKING-ACTION*") :warn)
                 (,(target-symbol (session-world s) "EGCL-EXT" "*INIT-HOOKS*") nil)
                 (,(standard-name s "*GENSYM-COUNTER*") 0)
                 ,@(io-bindings s nil))
             (,(intern "%INSTALL-ARITY-SIGNALLER" pkg))
             ,@(loop for init in initializers collect (list init))
             (,(standard-name s "APPLY") (function ,entry) ,args)))) nil t)
    run))
