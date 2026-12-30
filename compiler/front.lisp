;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Seed front end. Dynamic exits publish results in traced packets.
(in-package #:egcl.xc)

(defvar *elide-snapshots* t)

(defstruct core-function name arity minimum rest-p stack-rest-site homes operations types notinline trip-tests (recovery :all)
  ;; Operations whose callee may replace this frame in tail position.
  tail-calls
  ;; (OPERATION . FORM) in ascending order: each operation from OPERATION
  ;; on came from source FORM. Only resident compilations record these,
  ;; for DISASSEMBLE. FASLs do not keep them.
  sources debug-locals)

(defvar *record-debug-locals* nil)

;;; Every cons of the definition being lowered, so that forms a macro
;;; made are never shown as source. Nested lambdas share the outer set.
(defvar *core-source-conses* nil)

(defun source-cons-set (definition)
  ;; Skip the BLOCK that DEFUN wraps around the body, which nobody wrote.
  (let ((seen (make-hash-table :test 'eq))
        (pending (loop for form in (cdddr definition)
                       collect (if (and (consp form) (symbolp (car form))
                                        (string= (symbol-name (car form)) "BLOCK")
                                        (consp (cdr form)) (symbolp (cadr form)))
                                   (cddr form)
                                   form))))
    (loop while pending do
      (let ((x (pop pending)))
        (loop while (and (consp x) (not (gethash x seen))) do
          (setf (gethash x seen) t)
          (push (car x) pending)
          (setf x (cdr x)))))
    seen))

(define-condition t2-decline (error)
  ((name :initarg :name :reader decline-name)
   (site :initarg :site :reader decline-site)
   (operation :initarg :operation :reader decline-operation))
  (:report (lambda (c stream)
             (format stream "~A cannot lower ~S at Core site ~D. Use --tier T1."
                     (decline-name c) (decline-operation c) (decline-site c)))))

(defun fasl-core (core)
  (concatenate 'simple-vector
   (vector (core-function-arity core) (core-function-minimum core)
          (core-function-rest-p core) (core-function-homes core)
          (core-function-operations core) (core-function-types core)
          (core-function-notinline core) (core-function-trip-tests core)
          (core-function-recovery core))
   ;; Most functions keep the shorter vector. PACK-LINKED-CORE fills in
   ;; the empty field.
   (when (core-function-tail-calls core)
     (vector nil (core-function-tail-calls core)))))

(defun replaceable-callee-p (name policy)
  ;; Keep the caller of a standard or internal function on the stack:
  ;; ERROR and BREAK should show it, and a finite chain of library calls
  ;; cannot exhaust the stack. DEBUG 2 keeps every frame.
  (let* ((base (if (consp name) (second name) name))
         (package (and (symbolp base) (symbol-package base)))
         (text (and package (package-name package))))
    (and text (< (or (second (assoc 'debug policy)) 1) 2)
         (not (or (string= text "CL") (string= text "COMMON-LISP")
                  (and (>= (length text) 4) (string= text "EGCL" :end1 4)))))))

(defun frame-replacing-calls (core ops)
  ;; Tail calls that can jump. The callee must not find a dynamic or
  ;; control record owned by the frame it replaces, and no incoming
  ;; stack argument may lie between the callee and the caller's frame.
  (when (and (core-function-tail-calls core)
             (<= (or (core-function-minimum core) (core-function-arity core)) 6)
             (loop for op in ops
                   never (member (second op)
                                 '(:bind-special :bind-symbol :bind-symbols :bind-current :try-rebind
                                   :bind-lists :bind-progv :push-block :push-tags :push-catch :push-cleanup))))
    (loop for op in ops
          when (and (eq (second op) :forward-call) (<= (length (cddddr op)) 6)
                    (member (first op) (core-function-tail-calls core)))
            collect (first op))))

(defun packed-core-fields (body)
  ;; Flatten operation spines. Keep immediate objects in the unit graph
  ;; so repeated references to a private label retain EQ identity.
  (let ((fields (fasl-core body))
        (words (make-array 32 :adjustable t :fill-pointer 0)))
    (dolist (op (aref fields 4))
      (vector-push-extend (length op) words)
      (dolist (word op) (vector-push-extend word words)))
    (setf (aref fields 4) (coerce words 'simple-vector))
    fields))

(defun pack-linked-core (body)
  ;; A tenth field, when present, is the stack rest site. Live T2 uses it
  ;; only for code that never exits to T1.
  (let ((fields (packed-core-fields body)) (site (core-function-stack-rest-site body)))
    (when site
      (if (> (length fields) 9)
          (setf (aref fields 9) site)
          (setf fields (concatenate 'simple-vector fields (vector site)))))
    (cons (core-function-name body) fields)))

(defun symbol-index (s symbol)
  ;; Validate interned symbols against this world. Pool by identity even
  ;; when two uninterned symbols have the same spelling.
  (symbol-home (session-world s) symbol)
  (let ((pool (session-symbol-pool s)))
    (or (position symbol pool) (vector-push-extend symbol pool))))

(defun string-index (s value)
  (let ((pool (session-string-pool s)))
    ;; COMPILE retains the caller's objects. File literals can share
    ;; equal contents, but distinct live strings must stay distinct.
    (or (position value pool :test (if (live-literal-session-p s) #'eq #'equal))
        (vector-push-extend value pool))))

(defun literal-root (s value)
  (let ((indices (session-literal-indices s)))
    (or (gethash value indices)
        (setf (gethash value indices) (vector-push-extend value (session-literal-roots s))))))

(defun cold-literal-plan (s value patch-number)
  ;; The cold graph carries pairs, vectors and immediate edges. Record
  ;; incoming edges to pathnames and boxed numbers without copying the
  ;; source graph, which can be shared or cyclic.
  (let ((paths (world-pathname-literals (session-world s)))
        (plan (list value)) (seen (make-hash-table :test #'eq)) (pending nil))
    (labels ((visit (parent key x)
               (cond ((or (consp x) (simple-vector-p x))
                      (unless (gethash x seen)
                        (setf (gethash x seen) t)
                        (push x pending)))
                     ((and (numberp x) (not (typep x '(signed-byte 63))))
                      (funcall patch-number parent key x))
                     ((gethash x paths)
                      (push (cons parent key) (cdr plan))))))
      (visit plan :car value)
      (loop while pending for node = (pop pending) do
        (if (consp node)
            (progn (visit node :car (car node)) (visit node :cdr (cdr node)))
            (dotimes (i (length node)) (visit node i (aref node i))))))
    (when (cdr plan) plan)))

(defun encode-literal-graph (s &optional (start 0))
  "All directly loaded nodes come first. Interior nodes need no root
slots. Assign each ID before following any edge, including backedges."
  (let* ((roots (if (zerop start) (session-literal-roots s)
                    (subseq (session-literal-roots s) start)))
         (queue (make-array (length roots) :initial-contents roots
                            :fill-pointer t :adjustable t))
         (ids (make-hash-table :test #'eq))
         (symbol-ids (make-hash-table :test #'eq))
         (words (make-array 32 :adjustable t :fill-pointer 0)))
    (loop for sym across (session-symbol-pool s) for i from 0 do
      (setf (gethash sym symbol-ids) i))
    (loop for root across roots for i from 0 do (setf (gethash root ids) i))
    ;; Keep each serialized word as two unsigned 32-bit fixnums. Tagging
    ;; a signed 63-bit value before splitting could overflow the target.
    (labels ((put (low high)
               (vector-push-extend low words)
               (vector-push-extend high words))
             (reference (kind index)
               (check-type index (unsigned-byte 32))
               (put (logior kind (ash (ldb (byte 28 0) index) 4))
                    (ldb (byte 4 28) index)))
             (bit-word (bits start)
               (let ((word 0))
                 (dotimes (i 32 word)
                   (when (< (+ start i) (length bits))
                     (setf word (logior word (ash (aref bits (+ start i)) i)))))))
             (edge (item)
               (typecase item
                 (null (put egcl.abi::+edge-nil+ 0))
                 ((or cons simple-vector simple-bit-vector)
                  (reference egcl.abi::+edge-node+
                             (or (gethash item ids)
                                 (setf (gethash item ids) (vector-push-extend item queue)))))
                 (symbol (reference egcl.abi::+edge-symbol+
                                    (or (gethash item symbol-ids)
                                        (progn
                                          (symbol-home (session-world s) item)
                                          (setf (gethash item symbol-ids)
                                                (vector-push-extend item (session-symbol-pool s)))))))
                 (string (reference egcl.abi::+edge-string+ (string-index s item)))
                 (character (reference egcl.abi::+character-tag+ (char-code item)))
                 ((signed-byte 63)
                  (put (ash (ldb (byte 31 0) item) 1) (ldb (byte 32 31) item)))
                 ;; PATCH-NUMBER fills this edge before exposing its owner.
                 (number (put egcl.abi::+edge-nil+ 0))
                 (t (let ((cell (pathname-literal (session-world s) item)))
                      (unless cell (error "Unsupported literal graph element ~S" item))
                      (edge cell))))))
      ;; Zero introduces a pair. A vector stores length + 1 so a
      ;; two-element vector cannot be mistaken for a pair.
      (loop for i from 0 while (< i (length queue)) for node = (aref queue i) do
        (etypecase node
          (cons (put 0 0)
                (edge (car node))
                (edge (cdr node)))
          (simple-bit-vector
           ;; A high word of one distinguishes a packed leaf. Bit zero
           ;; is the low bit of the first word, independent of host order.
           (put (length node) 1)
           (loop for start from 0 below (length node) by 64 do
             (put (bit-word node start) (bit-word node (+ start 32)))))
          (simple-vector
           (put (1+ (length node)) 0)
           (loop for item across node do (edge item))))))
    words))

(defun standard-function-name-p (s name)
  (and name (symbolp name)
       (eq name (find-symbol (symbol-name name) (world-cl-package (session-world s))))))

(defun source-function-name-p (s name)
  ;; Private library names and primitive operations have fixed helpers.
  (let* ((base (if (consp name) (second name) name))
         (pkg (and (symbolp base) (symbol-package base)))
         (home (and pkg (public-package-name (session-world s) pkg))))
    (or (and (symbolp base) (null pkg) (world-resident (session-world s)))
        (and home (not (member home '("COMMON-LISP" "KEYWORD" "EGCL-PRIM" "EGCL" "EGCL-EXT" "EGCL-THREAD" "EGCL-FIBER" "EGCL-CLTL2" "EGCL-MOP")
                               :test #'equal))))))

(defun library-binding (s name)
  ;; Static calls and first-class symbol designators must share a slot.
  (let ((w (session-world s)))
    (when (and (symbolp name) (world-condition-package w)
               (eq (symbol-package name) (gethash "EGCL-EXT" (world-packages w)))
               (equal (symbol-name name) "EXIT"))
      (return-from library-binding (condition-symbol s "%EXIT-WITH-CODE")))
    (when (and (symbolp name) (world-condition-package w)
               (eq (symbol-package name) (gethash "EGCL" (world-packages w)))
               (member (symbol-name name) '("%EXIT" "%SAVE-IMAGE") :test #'equal))
      (return-from library-binding (condition-symbol s (symbol-name name))))
    (when (and (symbolp name) (world-package-library w)
               (eq (symbol-package name) (gethash "EGCL-FIBER" (world-packages w)))
               (member (symbol-name name) '("LIST-ALL-FIBERS" "PRINT-FIBER-BACKTRACE"
                                             "FIBER-PIN" "FIBER-UNPIN" "FIBER-CAN-YIELD-P"
                                             "CANCEL-FIBER" "FIBER-CANCELLATION-REQUESTED-P" "CHECK-FIBER-CANCELLATION" "FIBER-SLEEP" "FIBER-PARK"
                                             "FIBER-ERROR-FIBER" "FIBER-ERROR-CAUSE"
                                             "MAKE-FIBER" "FIBER-P" "CURRENT-FIBER" "FIBER-NAME"
                                             "FIBER-STATE" "FIBER-ALIVE-P" "FIBER-CARRIER-THREAD" "FIBER-YIELD"
                                             "FIBER-JOIN" "FIBER-RESULT" "FIBER-ERROR-P" "SCHEDULER-GROUP-P"
                                             "SCHEDULER-GROUP-CARRIERS" "START-FIBERS" "SUBMIT-FIBER" "FINISH-FIBERS"
                                             "RUN-FIBERS" "FIBER-GROUP-DONE-P") :test #'equal))
      (return-from library-binding
        (intern (concatenate 'string "%" (symbol-name name)) (world-package-library w))))
    (when (and (symbolp name) (world-package-library w)
               (eq (symbol-package name) (gethash "EGCL-THREAD" (world-packages w)))
               (member (symbol-name name) '("MAKE-THREAD" "JOIN-THREAD" "CURRENT-THREAD" "THREAD-NAME" "THREAD-ALIVE-P" "ALL-THREADS" "THREAD-YIELD" "INTERRUPT-THREAD" "PRINT-THREAD-BACKTRACE"
                                             "MAKE-MUTEX" "MUTEX-P" "GRAB-MUTEX" "RELEASE-MUTEX" "MAKE-CONDITION-VARIABLE" "CONDITION-VARIABLE-P" "CONDITION-WAIT" "CONDITION-NOTIFY" "CONDITION-BROADCAST" "THREAD-P") :test #'equal))
      (return-from library-binding
        (intern (concatenate 'string "%" (symbol-name name)) (world-package-library w))))
    (when (and (symbolp name) (world-package-library w)
               (eq (symbol-package name) (gethash "EGCL-FFI" (world-packages w)))
               (member (symbol-name name) '("EMBED-FOREIGN-LIBRARY" "EMBEDDED-FOREIGN-LIBRARIES" "EMBEDDED-FOREIGN-LIBRARY-P" "LOAD-EMBEDDED-LIBRARY") :test #'equal))
      (return-from library-binding
        (intern (concatenate 'string "%" (symbol-name name)) (world-package-library w))))
    (when (and (symbolp name) (world-package-library w)
               (eq (symbol-package name) (gethash "EGCL-EXT" (world-packages w)))
               (member (symbol-name name) '("MAP-READTABLE-MACRO-CHARACTERS" "READTABLE-BASE-CHAR-PREFERENCE")
                       :test #'equal))
      (return-from library-binding
        (intern (concatenate 'string "%" (symbol-name name)) (world-package-library w))))
    (when (and (symbolp name) (world-hash-package w)
               (eq (symbol-package name) (gethash "EGCL-EXT" (world-packages w)))
               (equal (symbol-name name) "HASH-TABLE-WEAKNESS"))
      (return-from library-binding (intern "%HASH-TABLE-WEAKNESS" (world-hash-package w))))
    (when (and (symbolp name) (world-package-library w)
               (eq (symbol-package name) (gethash "EGCL" (world-packages w)))
               (equal (symbol-name name) "%STORE-DOCUMENTATION"))
      (return-from library-binding (intern "%STORE-DOCUMENTATION" (world-package-library w))))
    ;; EGCL::FILE-STREAM-PATHNAME is the input library's, for PATHNAME.
    (when (and (symbolp name) (world-input-package w)
               (eq (symbol-package name) (gethash "EGCL" (world-packages w)))
               (equal (symbol-name name) "FILE-STREAM-PATHNAME"))
      (return-from library-binding (intern "%FILE-STREAM-PATHNAME" (world-input-package w))))
    ;; The MOP's functions are %-named in the MOP library.
    (when (and (symbolp name) (world-mop-package w)
               (eq (symbol-package name) (gethash "EGCL-MOP" (world-packages w)))
               (member (symbol-name name) *mop-library-functions* :test #'equal))
      (return-from library-binding
        (intern (concatenate 'string "%" (symbol-name name)) (world-mop-package w))))
    (when (and (symbolp name) (world-mop-package w)
               (eq (symbol-package name) (gethash "EGCL-EXT" (world-packages w)))
               (member (symbol-name name) (quote ("FUNCALLABLE-INSTANCE-FUNCTION" "SET-FUNCALLABLE-INSTANCE-FUNCTION")) :test (function equal)))
      (return-from library-binding
        (intern (concatenate (quote string) "%" (symbol-name name)) (world-mop-package w))))
    (when (and (symbolp name) (world-package-library w)
               (eq (symbol-package name) (gethash "EGCL-EXT" (world-packages w)))
               (member (symbol-name name) '("SAVE-LISP-AND-DIE" "RAW-COMMAND-LINE-ARGUMENTS" "RUN-PROGRAM" "EMBED-FILE" "EMBEDDED-FILE-P" "EMBEDDED-FILES" "EVENTS-START" "EVENTS-STOP" "EVENTS-COUNT" "EVENTS-RESET" "EVENTS-REPORT" "EVENTS-JSON" "EVENTS-SUMMARY" "DUMP-THREADS" "RETAINING-PATH" "DIAGNOSTIC-REPORT" "FLIGHT-JSON" "WATCHDOG-KICK" "MEMORY-SNAPSHOT" "MEMORY-DIFF" "ADD-PACKAGE-LOCAL-NICKNAME" "REMOVE-PACKAGE-LOCAL-NICKNAME" "PACKAGE-LOCAL-NICKNAMES" "PACKAGE-LOCALLY-NICKNAMED-BY-LIST" "FLOAT-TRAPS" "SET-FLOAT-TRAPS" "FUNCTION-TIER" "FUNCTION-INVOKE-COUNT" "EXPLAIN-OPTIMIZATION" "GENERIC-METHOD-PROFILE" "GENERIC-RECEIVER-PROFILE" "GENERIC-RECEIVER-PROFILE-COUNT" "GENERIC-RECEIVER-PROFILE-DISTINCT-COUNT" "GETENV" "SETENV" "UNSETENV" "GETCWD" "CHDIR" "DELETE-DIRECTORY" "%BUILD-FINGERPRINT") :test #'equal))
      (return-from library-binding
        (intern (concatenate 'string "%" (symbol-name name))
                (if (member (symbol-name name) '("GENERIC-METHOD-PROFILE" "GENERIC-RECEIVER-PROFILE" "GENERIC-RECEIVER-PROFILE-COUNT" "GENERIC-RECEIVER-PROFILE-DISTINCT-COUNT") :test #'equal)
                    (world-mop-package w) (world-package-library w))))))
  (when (standard-function-name-p s name)
    (when (and (eq name (standard-name s "COMPILE-FILE")) (world-package-library (session-world s)))
      (return-from library-binding (intern "%COMPILE-SOURCE" (world-package-library (session-world s)))))
    (when (and (eq name (standard-name s "LOAD")) (world-package-library (session-world s)))
      (return-from library-binding (intern "%LOAD-SOURCE" (world-package-library (session-world s)))))
    ;; The resident compiler implements COMPILE itself.
    (let ((xc (and (eq name (standard-name s "COMPILE")) (world-resident (session-world s))
                   (registered-package (session-world s) "EGCL.XC"))))
      (when xc
        (return-from library-binding (intern "COMPILE-FUNCTION" xc))))
    (let ((w (session-world s)) (op (symbol-name name)))
      (multiple-value-bind (entry key) (library-function-entry op)
        (let ((pkg (cond (key (library-function-package w key))
                      ((member op '("READ-FROM-STRING" "READ-PRESERVING-WHITESPACE") :test #'equal) (world-reader-package w))
                      ((equal op "ARRAY-DISPLACEMENT") (world-vector-package w))
                      ((member op '("MAKE-CONCATENATED-STREAM" "CONCATENATED-STREAM-STREAMS"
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
                                    "SET" "SYMBOL-VALUE" "FDEFINITION" "FBOUNDP" "FMAKUNBOUND" "SYMBOL-FUNCTION" "BOUNDP" "MAKUNBOUND") :test #'equal)
                       (world-package-library w))
                      ((member op '("INTEGERP" "ABS" "GCD" "INTEGER-LENGTH" "MINUSP" "*" "/" "NUMERATOR" "DENOMINATOR" "BYTE" "LOGAND" "LOGIOR" "LOGXOR" "LOGANDC2" "ASH" "EXPT" "CEILING" "MAX" "MOD" "MIN" "LOGNOT" "LOGBITP" "LDB" "COMPLEX" "COMPLEXP" "REALPART" "IMAGPART" "RANDOM" "PARSE-INTEGER" "DIGIT-CHAR-P" "1+" "1-" "PLUSP" "ZEROP" "/=" "=" "<" ">" "<=" ">=") :test #'equal) (world-number-package w))
                      ((member op '("PRINT-OBJECT" "SLOT-UNBOUND" "NO-APPLICABLE-METHOD" "UPDATE-INSTANCE-FOR-REDEFINED-CLASS" "MAKE-INSTANCES-OBSOLETE" "COMPUTE-APPLICABLE-METHODS" "DESCRIBE-OBJECT" "SHARED-INITIALIZE" "UPDATE-INSTANCE-FOR-DIFFERENT-CLASS" "SLOT-MISSING" "NO-NEXT-METHOD" "FUNCTION-KEYWORDS" "MAKE-LOAD-FORM" "DOCUMENTATION" "FIND-METHOD" "REMOVE-METHOD" "ADD-METHOD" "ALLOCATE-INSTANCE" "METHOD-QUALIFIERS" "SUBTYPEP" "MAKE-INSTANCE" "INITIALIZE-INSTANCE" "CHANGE-CLASS" "REINITIALIZE-INSTANCE" "TYPEP"
                                    "SLOT-EXISTS-P" "SLOT-VALUE" "SLOT-BOUNDP" "SLOT-MAKUNBOUND" "FIND-CLASS" "CLASS-NAME" "CLASS-OF") :test #'equal)
                       (world-mop-package w))
                      ((member op '("MAKE-STRING-INPUT-STREAM" "OPEN" "CLOSE" "READ-SEQUENCE" "PEEK-CHAR" "WRITE-BYTE" "READ-BYTE" "READ-CHAR"
                                    "READ-LINE" "FILE-POSITION") :test #'equal)
                       (world-input-package w))
                      ((member op '("MAKE-STRING-OUTPUT-STREAM" "GET-OUTPUT-STREAM-STRING"
                                    "WRITE-STRING" "WRITE-LINE" "WRITE-SEQUENCE" "FRESH-LINE" "TERPRI" "PRINC" "WRITE-CHAR" "STRING" "FORMAT") :test #'equal)
                       (world-stream-package w))
                      ((member op '("PRINT-NOT-READABLE-OBJECT" "STREAM-ERROR-STREAM" "CELL-ERROR-NAME" "PACKAGE-ERROR-PACKAGE" "FILE-ERROR-PATHNAME"
                                    "RESTART-NAME" "FIND-RESTART" "COMPUTE-RESTARTS" "INVOKE-RESTART"
                                    "INVOKE-RESTART-INTERACTIVELY" "STORE-VALUE" "USE-VALUE"
                                    "CONTINUE" "ABORT" "MUFFLE-WARNING"
                                    "MAKE-CONDITION" "WARN" "SIGNAL" "ERROR" "TYPE-ERROR-DATUM"
                                    "ARITHMETIC-ERROR-OPERATION" "ARITHMETIC-ERROR-OPERANDS"
                                    "TYPE-ERROR-EXPECTED-TYPE" "SIMPLE-CONDITION-FORMAT-CONTROL"
                                    "SIMPLE-CONDITION-FORMAT-ARGUMENTS") :test #'equal)
                       (world-condition-package w))
                      ((or (member name *ordinal-accessors*) (member name *composed-accessors*)
                           (member name '(rest nth nthcdr))
                           (assoc op *sequence-scans* :test #'equal)
                           (member op '("ENDP" "ACONS" "CONSTANTLY" "COPY-TREE" "MAKE-LIST" "PAIRLIS" "BUTLAST" "MEMBER-IF"
                                        "REDUCE" "SUBSTITUTE" "SUBSTITUTE-IF" "SUBSTITUTE-IF-NOT" "STRING=" "CHAR=" "ELT" "REVERSE" "MAPC" "LIST*" "APPLY" "EVERY" "SUBSEQ" "MAPHASH" "MAP-INTO" "COPY-SEQ" "SOME" "NRECONC" "REPLACE" "ASSOC" "NREVERSE" "MAP" "COERCE" "CONCATENATE" "MEMBER" "ADJOIN"
                                        "MAPCAR" "REMOVE" "REMOVE-IF" "REMOVE-IF-NOT"
                                        "SET-DIFFERENCE" "INTERSECTION" "SET-EXCLUSIVE-OR" "MAKE-SEQUENCE"
                                        "LIST-LENGTH" "DELETE-DUPLICATES" "REMOVE-DUPLICATES"
                                        "SORT" "STABLE-SORT" "EQUALP" "STRING-EQUAL" "STRING-UPCASE" "CHAR-UPCASE" "STRING-TRIM" "STRING-LEFT-TRIM" "STRING-RIGHT-TRIM"
                                        "STRING-DOWNCASE" "CHAR-DOWNCASE" "STRING<" "COPY-LIST" "NCONC" "LDIFF" "LAST" "APPEND" "SEARCH") :test #'equal))
                       (world-sequence-package w))
                      ((member op '("MAKE-HASH-TABLE" "GETHASH" "REMHASH" "CLRHASH"
                                    "HASH-TABLE-COUNT" "HASH-TABLE-SIZE" "HASH-TABLE-TEST"
                                    "HASH-TABLE-P" "EQL" "EQUAL") :test #'equal)
                       (world-hash-package w)))))
          (when pkg (intern (library-private-name op entry) pkg)))))))

(defun guard-error-name (s op)
  (condition-symbol s (ecase op
                        ((:branch-real-ge :real-compare) "%REAL-ERROR")
                        (:rational-divide "%DIVIDE-ERROR")
                        (:rational-numerator "%NUMERATOR-ERROR")
                        (:rational-denominator "%DENOMINATOR-ERROR")
                        ((:logand :logior :logxor :integer-product) "%LOGAND-ERROR")
                        (:add "%ADD-ERROR") (:sub "%SUB-ERROR") (:rational-product "%PRODUCT-ERROR")
                        ((:car :cdr) "%LIST-TYPE-ERROR")
                        (:length "%SEQUENCE-TYPE-ERROR")
                        (:char-code "%CHARACTER-TYPE-ERROR")
                        (:code-char "%CODE-TYPE-ERROR")
                        ((:svref :svstore) "%SVREF-ERROR")
                        ((:aref :store) "%AREF-ERROR")
                        ((:char :char-store) "%CHAR-ERROR")
                        ((:schar :schar-store) "%SCHAR-ERROR"))))

(defstruct local-target push depth exits keep)

(defun forward-local-results (ops fresh-id)
  ;; Walk backwards so only forward jumps through labels can qualify.
  ;; Any effect, including a poll or cleanup, stops propagation. Keep
  ;; shared landing pads for predecessors that still carry a packet.
  (let ((labels (make-hash-table)) (returning nil) (result nil))
    (dolist (op (nreverse ops) result)
      (push op result)
      (case (second op)
        (:label (when returning (setf (gethash (third op) labels) returning)))
        (:jump (setf returning (gethash (third op) labels)))
        (:return-saved (setf returning t))
        (:bind-values
         ;; A single destination consumes only the primary. Retain the
         ;; binding for packet-bearing predecessors, including nonlocal
         ;; exits. Share a new label just beyond it for direct edges.
         (setf returning (and (third op) (null (cdddr op)) (list result nil))))
        ((:save-values :save-call)
         (cond
           ((consp returning)
            (let* ((bind (first returning)) (dst (third (car bind))))
              (unless (second returning)
                (let ((label (gensym)))
                  (setf (second returning) label)
                  (push (list (funcall fresh-id) :label label)
                        (cdr bind))))
              ;; Fallthrough may cross a shared landing label. Bypass
              ;; the packet consumer on this edge only, leaving it in
              ;; place for predecessors that still deliver a packet.
              (if (eq (second (second result)) :jump)
                  (setf (third (second result)) (second returning))
                  (push (list (funcall fresh-id) :jump (second returning))
                        (cdr result)))
              (if (eq (second op) :save-call)
                  (setf (second op) :call (third op) dst)
                  ;; Every source has already run, even the ignored ones.
                  (setf (cdr op) (if (cddr op) (list :copy dst (third op))
                                     (list :nil dst))))))
           ((eq returning t)
            (setf (second op) (if (eq (second op) :save-values) :return :forward-call))
            ;; No other path can enter an unlabeled successor.
            (when (member (second (second result)) '(:jump :return-saved))
              (pop (cdr result)))))
         (setf returning nil))
        (otherwise (setf returning nil))))))

(defun split-scalar-cleanups (ops fresh-id notinline)
  ;; A fresh primary result and a single cleanup call need no packet
  ;; on normal completion. Disarm before calling the cleanup. Any new
  ;; transfer must go to the outer owner. Preserve the original landing
  ;; and suspended packet for nonlocal exits, including GO and THROW.
  (flet ((fresh (&rest args) (cons (funcall fresh-id) args)))
    (loop for tail on ops
          when (eq (second (car tail)) :call) do
            (let* ((body (car tail)) (rest (cdr tail)) (value (first rest))
                   (begin (second rest)) (landing (third rest))
                   (cleanup (fourth rest)) (end (fifth rest)))
              (when (and (eq (second value) :save-values) (null (cdddr value))
                         (eql (third body) (third value))
                         (eq (second begin) :begin-cleanup)
                         (eq (second landing) :label)
                         (eq (second cleanup) :call)
                         (not (member (first cleanup) notinline))
                         (eq (second end) :end-cleanup))
                (let ((join (gensym)))
                  ;; END-CLEANUP on the exceptional edge resumes the
                  ;; transfer. Balance its structural fallthrough for SSA.
                  (setf (cdr tail)
                        (list* begin (fresh :end-cleanup) (apply #'fresh (cdr cleanup))
                               (fresh :jump join)
                               landing cleanup end (fresh :bind-values (third value))
                               (fresh :label join) value (nthcdr 5 rest))))))))
  ops)

(defun lower-local-exits (ops fresh-id notinline)
  ;; Only run on freshly lowered code, before home reuse. Each target has
  ;; a private home. LIFT-LAMBDA closes over it by consing the token into
  ;; an environment. Imported tokens have no target in this function.
  (let ((stack nil) (pops nil) (depth 0) (labels (make-hash-table)))
    (labels ((owner (home)
               (loop for frame in stack
                     when (and (local-target-p frame) (eql home (third (local-target-push frame))))
                       return frame))
             (edge (label d)
               (when d (setf (gethash label labels) d)))
             (close-target (frame end)
               ;; Only cross scopes with an unconditional, non-signalling
               ;; restore. A cleanup may run user code and a list binding
               ;; may have skipped installation for an empty name list.
               (let ((start (local-target-push frame)))
                 ;; A closure can still return through the token. Direct
                 ;; exits at the block's packet depth can instead restore
                 ;; their bindings and disarm the target themselves.
                 (when (and (local-target-keep frame) (eq (second start) :push-block)
                            (eq egcl.abi::*machine-target* :x64))
                   (dolist (exit (local-target-exits frame))
                     (destructuring-bind (op crossed) exit
                       (when (and (member :unbind-special crossed)
                                  (every (lambda (inner)
                                           (or (eq inner :unbind-special)
                                               (and (local-target-p inner)
                                                    (null (second (local-target-push inner))))))
                                         crossed))
                         (unless pops (setf pops (make-hash-table)))
                         (setf (gethash (first op) pops)
                               (append (remove-if #'local-target-p crossed) '(:pop-target))
                               (cdr op) (list :jump (fourth start)))))))
                 (unless (or (local-target-keep frame)
                             (loop for (nil crossed) in (local-target-exits frame)
                                   thereis (some (lambda (inner)
                                                   (or (null inner)
                                                       (and (local-target-p inner)
                                                            (second (local-target-push inner)))))
                                                 crossed)))
                   (dolist (exit (local-target-exits frame))
                     (let* ((op (first exit))
                            (label (if (eq (second op) :go)
                                       (nth (fourth op) (cdddr start))
                                       (fourth start))))
                       (let ((restores (remove-if #'local-target-p (second exit))))
                         (when restores
                           (unless pops (setf pops (make-hash-table)))
                           (setf (gethash (first op) pops) restores)))
                       (setf (cdr op) (list :jump label))))
                   (setf (second start) nil (second end) nil)))))
      (dolist (op ops)
        (let ((kind (second op)) (arg (third op)))
          ;; The front end emits balanced lexical scopes even after a
          ;; transfer. Packet depth follows the reachable paths instead.
          (case kind
            ((:push-block :push-tags)
             (push (make-local-target :push op :depth depth) stack)
             (if (eq kind :push-tags)
                 (dolist (label (cdddr op)) (edge label depth))
                 (edge (fourth op) (and depth (1+ depth)))))
            (:pop-target (close-target (pop stack) op))
            ((:push-cleanup :push-catch)
             (push (and (eq kind :push-catch) :pop-catch) stack)
             (edge (if (eq kind :push-cleanup) arg (fourth op)) (and depth (1+ depth))))
            ((:bind-special :bind-symbol) (push :unbind-special stack))
            ((:bind-lists :bind-progv) (push nil stack))
            ((:pop-catch :end-cleanup :unbind-special :end-progv) (pop stack))
            (:cons
             (let ((frame (owner (fourth op))))
               (when frame (setf (local-target-keep frame) t))))
            ((:go :return-from)
             (let ((frame (owner arg)))
               (when frame
                 (if (and depth (local-target-depth frame)
                          (= depth (+ (local-target-depth frame)
                                      (if (eq kind :go) 0 1))))
                     (push (list op (ldiff stack (member frame stack)))
                           (local-target-exits frame))
                     (setf (local-target-keep frame) t))))
             (setf depth nil))
            (:label (setf depth (or depth (gethash arg labels))))
            (:jump (edge arg depth) (setf depth nil))
            (:branch-nil (edge (fourth op) depth))
            ((:branch-eq :branch-real-ge :exit-ge :exit-lt) (edge (fifth op) depth))
            ((:return :return-saved :throw :numeric-failure) (setf depth nil))
            ((:save-call :save-invoke :save-values) (when depth (incf depth)))
            ((:take-primary :bind-values :nth-value) (when depth (decf depth)))
            ((:combine-values :invoke-packet)
             (when depth (setf depth (1+ (- depth arg))))))))
      (assert (null stack))
      ;; Restore innermost first, only on the direct exit edge.
      (when pops
        (let ((result nil) (returns (make-hash-table)))
          (loop for (label next) on ops
                when (and (eq (second label) :label) (eq (second next) :return-saved))
                  do (setf (gethash (third label) returns) t))
          (dolist (op ops)
            (let ((restores (gethash (first op) pops)))
              ;; Only captured block exits above add :pop-target. Up to
              ;; three evaluated values can return in registers without
              ;; preparing a packet or allocating tail storage.
              (when (and (member :pop-target restores)
                         (eq (second (car result)) :save-values)
                         (<= (length (cddr (car result))) 3)
                         (gethash (third op) returns))
                (setf (cdr op) (cons :return (cddr (pop result)))))
              (dolist (restore restores)
                (push (list (funcall fresh-id) restore) result)))
            (push op result))
          (setf ops (nreverse result))))
      (forward-local-results (split-scalar-cleanups (delete-if-not #'second ops) fresh-id notinline)
                             fresh-id))))

;; The private library packages and standard CL operator identities
;; are fixed for a file. Never cache user bindings or macro expansions.
(defstruct operator-groups
  pinned-index numeric-primitives require-ops env-ops cell-ops key-ops vector-functions array-operators control-operators)

(defun lowering-operators (s pinned-index)
  (let ((groups (session-operator-groups s)))
    (when (and groups (eq pinned-index (operator-groups-pinned-index groups)))
      (return-from lowering-operators groups)))
  (let* ((world (session-world s))
         (library (world-vector-package world))
         (hashes (world-hash-package world))
         (streams (world-stream-package world))
         (sequences (world-sequence-package world))
         (packages (world-package-library world))
         (numeric-primitives
           (let ((pkg (lookup-package world "EGCL-PRIM"))
                 (numbers (world-number-package world)))
             (append (list (cons *ash-right* :ash-right) (cons *binary-logior* :logior)
                           (cons *binary-logxor* :logxor) (cons *try-ash* :try-ash)
                           (cons *integer-product* :integer-product))
                     (when numbers
                       (list (cons (intern "%ASH-RIGHT" numbers) :ash-right)
                             (cons (intern "%PRODUCT" numbers) :rational-product)
                             (cons (intern "%REAL-COMPARE" numbers) :real-compare)
                             (cons (intern "%RATIONAL-DIVIDE" numbers) :rational-divide)
                             (cons (intern "%RATIONAL-NUMERATOR" numbers) :rational-numerator)
                             (cons (intern "%RATIONAL-DENOMINATOR" numbers) :rational-denominator)
                             (cons (intern "%MAKE-COMPLEX" numbers) :make-complex)
                             (cons (intern "%COMPLEX-REAL" numbers) :complex-real)
                             (cons (intern "%COMPLEX-IMAG" numbers) :complex-imag)))
                     (list (cons (find-symbol "U16LE" pkg) :u16le)
                           (cons (find-symbol "SINGLE-BITS" pkg) :single-bits)
                           (cons (find-symbol "BITS-SINGLE" pkg) :bits-single)
                           (cons (find-symbol "WORDS-DOUBLE" pkg) :words-double)
                           (cons (find-symbol "DOUBLE-LOW" pkg) :double-low)
                           (cons (find-symbol "DOUBLE-HIGH" pkg) :double-high)))))
         (require-ops
           (cons *require-result*
                 (loop for pkg in (list library hashes sequences streams
                                        (world-mop-package world) (world-input-package world)
                                        (world-number-package world) (world-condition-package world)
                                        packages)
                       when pkg collect (intern "%REQUIRE" pkg))))
         (env-ops (when packages
                    (append (loop for op in '("%ENV-READ" "%ENV-WRITE" "%ENV-REMOVE" "%BUILD-ID" "%RUNTIME-VERSION" "%CURRENT-DIRECTORY" "%CHANGE-DIRECTORY")
                                  collect (intern op packages))
                            (let ((input (world-input-package world)))
                              (when input
                                (append (loop for name in '("%OPEN-INPUT" "%NEXT-OCTET" "%SEEK-INPUT" "%RELEASE-INPUT")
                                              collect (intern name input))
                                        (list (intern "%REMOVE-DIRECTORY" packages)
                                              (intern "%STDIN-LINE" input)
                                              (intern "%STDOUT" streams)
                                              (intern "%STDERR" streams)
                                              (intern "%PROCESS-ARGV" packages)
                                              (intern "%CAPTURE-PROCESS" packages)
                                              (intern "%CANONICAL-PATH" packages)
                                              (intern "%MODIFIED-SECONDS" packages)
                                              (intern "%CREATE-DIRECTORY" packages)
                                              (intern "%OPEN-OUTPUT" input)
                                              (intern "%FILE-WRITE" input)
                                              (intern "%FILE-CHARACTER" input)
                                              (intern "%UNLINK" packages)
                                              (intern "%RENAME" packages)
                                              (intern "%TTY-INPUT" input)
                                              (intern "%DIRECTORY-ENTRIES" packages)
                                              ;; Retired text bridge; its position is mode 27.
                                              (intern "%NATIVE-REQUEST" packages)
                                              (intern "%EVENT-CONTROL" packages)
                                              (intern "%NATIVE-BODY" packages)
                                              (intern "%EMBEDDED-LIBRARY" packages))))))))
         (cell-ops (when packages
                     (append (loop for name in '("%READ-CELL" "%WRITE-CELL" "%CLEAR-CELL" "%CHANGE-HOME"
                                                 "%READ-PLIST" "%WRITE-PLIST" "%WRITE-CAR" "%WRITE-CDR")
                                   collect (intern name packages))
                             (list pinned-index (intern "%READ-FUNCTION" packages)
                                   (intern "%CLEAR-FUNCTION" packages) (intern "%RESTORE-FUNCTION" packages)
                                   (intern "%RESERVE-FUNCTION" packages))
                             (when hashes (list (intern "%CALLABLE-BINDING" hashes))))))
         ;; Positions are runtime key-operation modes. Integer kernels
         ;; for bignums share the same noncollecting buffer helper.
         (key-ops (when hashes
                    (let ((numbers (world-number-package world)))
                      (list (intern "%KEY-HASH" hashes) (intern "%SAME-NUMBER-OR-OBJECT" hashes)
                            (if numbers (intern "%INTEGER-OPERATION" numbers) (make-symbol "UNUSED"))
                            (if streams (intern "%BIGNUM-TEXT" streams) (make-symbol "UNUSED"))
                            (make-symbol "ARITY-ERROR") *fixnum-mod*))))
         (vector-functions (mapcar (lambda (name) (standard-name s name))
                                   '("VECTORP" "ARRAY-ELEMENT-TYPE" "UPGRADED-ARRAY-ELEMENT-TYPE" "BIT" "SBIT" "ADJUSTABLE-ARRAY-P" "ARRAY-HAS-FILL-POINTER-P"
                                     "ARRAY-DIMENSIONS" "ARRAY-DISPLACEMENT" "FILL-POINTER" "VECTOR-PUSH" "VECTOR-PUSH-EXTEND" "VECTOR-POP")))
         (control-operators
           (mapcar (lambda (name) (standard-name s name))
                   '("BLOCK" "RETURN-FROM" "TAGBODY" "GO" "PROGV" "CATCH" "THROW"
                     "UNWIND-PROTECT" "MULTIPLE-VALUE-PROG1" "MULTIPLE-VALUE-CALL")))
         (array-operators (mapcar (lambda (name) (standard-name s name))
                                  '("VECTOR" "MAKE-ARRAY" "MAKE-STRING" "LENGTH" "ARRAY-TOTAL-SIZE" "SVREF" "ROW-MAJOR-AREF"))))
    (make-operator-groups :pinned-index pinned-index :numeric-primitives numeric-primitives
                          :require-ops require-ops :env-ops env-ops :cell-ops cell-ops
                          :key-ops key-ops :vector-functions vector-functions
                          :array-operators array-operators :control-operators control-operators)))

;; Index resolved homes before packing or assigning recovery locations.
;; Copies link two homes even at joins. An unknown input or an observable
;; use disqualifies the whole connected group, including all predecessors.
(defun pair-component (start reads writes seen)
  (let ((pending (list start)) members car-p cdr-p escape (safe t))
    (loop while pending for home = (pop pending) do
      (unless (aref seen home)
        (setf (aref seen home) t)
        (push home members)
        (dolist (op (aref writes home))
          (case (second op)
            (:copy (push (fourth op) pending))
            (:cons)
            (otherwise (setf safe nil))))
        (dolist (op (aref reads home))
          (case (second op)
            (:copy (push (third op) pending))
            (:car (setf car-p t))
            (:cdr (setf cdr-p t))
            ((:return :save-call :forward-call)
             (when (and escape (not (eq escape op))) (setf safe nil))
             (setf escape op))
            (otherwise (setf safe nil))))))
    (when safe (values members car-p cdr-p escape))))

(defun sink-terminal-pair (ops members reads writes escape edits homes id)
  ;; One immutable origin gives every alias the same identity. Keep its
  ;; fields in two traced slots across calls, polls and deoptimization.
  ;; A terminal use cannot flow back to a scalar read after mutation.
  (let (producer branch)
    (dolist (home members)
      (let ((defs (aref writes home)))
        (unless (= 1 (length defs)) (return-from sink-terminal-pair homes))
        (when (eq (second (car defs)) :cons)
          (when producer (return-from sink-terminal-pair homes))
          (setf producer (car defs)))))
    (unless (and producer (< homes egcl.abi::+home-limit+))
      (return-from sink-terminal-pair homes))
    ;; A callee can transfer to a local landing pad and observe the
    ;; same pair there after mutation. Keep its address in that case.
    (when (and (member (second escape) '(:save-call :forward-call))
               (some (lambda (op) (member (second op) '(:push-catch :push-tags :push-block :push-cleanup)))
                     ops))
      (return-from sink-terminal-pair homes))
    (loop for (op next) on (member producer ops) do
      (when (member (second op) '(:branch-nil :branch-eq :branch-real-ge :exit-ge))
        (setf branch t))
      (when (eq op escape)
        (unless (and branch (or (member (second op) '(:return :forward-call)) (eq (second next) :return-saved)))
          (return-from sink-terminal-pair homes))
        (return))
      finally (return-from sink-terminal-pair homes))
    (let* ((head (third producer)) (tail homes)
           (args (if (eq (second escape) :return) (cddr escape) (cddddr escape)))
           (actuals (loop for home in members when (member home args) collect home))
           (object (first actuals)))
      (unless object (return-from sink-terminal-pair homes))
      ;; Reuse the constructor's ID at its new site. Fresh IDs on the
      ;; copies cannot collide with any other rewritten instruction.
      (setf (gethash producer edits)
            (list (list (incf id) :copy head (fourth producer))
                  (list (incf id) :copy tail (fifth producer))))
      (dolist (home members)
        (dolist (op (aref reads home))
          (case (second op)
            (:copy (setf (gethash op edits) nil))
            ((:car :cdr)
             (setf (gethash op edits)
                   (list (list (first op) :copy (third op)
                               (if (eq :car (second op)) head tail))))))))
      ;; Other independent objects may be exposed by the same operation.
      (setf (gethash escape edits)
            (cons (list (first producer) :cons object head tail)
                  (append (loop for alias in (rest actuals)
                                collect (list (incf id) :copy alias object))
                          (or (gethash escape edits) (list escape)))))
      (values (1+ homes) id))))

(defun project-pairs (ops seeds reads writes edits homes id)
  (let ((seen (make-array (length reads) :initial-element nil))
        (tails (make-array (length reads) :initial-element nil)))
    (dolist (start seeds)
      (multiple-value-bind (members car-p cdr-p escape) (pair-component start reads writes seen)
        (when (and escape (or car-p cdr-p))
          (multiple-value-bind (size last-id)
              (sink-terminal-pair ops members reads writes escape edits homes id)
            (setf homes size id (or last-id id))))
        (when (and members (not escape))
          ;; Parallel data flow for the two fields. Each edge, including
          ;; a loop backedge, copies the fields at the original write.
          (let ((both (and car-p cdr-p)))
            (when (or (not both) (<= (+ homes (length members)) egcl.abi::+home-limit+))
              (when both
                (dolist (home members)
                  (setf (aref tails home) homes)
                  (incf homes)))
              (dolist (home members)
                (dolist (op (aref writes home))
                  (let* ((a (fourth op))
                         (d (if (eq (second op) :cons) (fifth op) (aref tails a))))
                    (setf (gethash op edits)
                          (cond (both
                                 (list (list (first op) :copy home a)
                                       (list (incf id) :copy (aref tails home) d)))
                                (car-p (list (list (first op) :copy home a)))
                                (cdr-p (list (list (first op) :copy home
                                                   (if (eq (second op) :copy) a d))))))))
                (dolist (op (aref reads home))
                  (when (member (second op) '(:car :cdr))
                    (setf (gethash op edits)
                          (list (list (first op) :copy (third op)
                                      (if (and both (eq (second op) :cdr))
                                          (aref tails home) home))))))))))))
    homes))

(defun project-rest (root packet prefix reads writes edits homes)
  ;; Each alias names a suffix. Propagate its depth through copies, then
  ;; verify every incoming edge agrees, including joins and backedges.
  (let ((depth (make-array homes :initial-element nil))
        (pending (list root)) members (width 0))
    (setf (aref depth root) 0)
    (loop while pending for home = (pop pending) for i = (aref depth home) do
      (push home members)
      (dolist (op (aref reads home))
        (case (second op)
          ((:copy :cdr)
           (let ((dst (third op)) (n (if (eq (second op) :copy) i (1+ i))))
             (cond ((null (aref depth dst))
                    (setf (aref depth dst) n)
                    (push dst pending))
                   ((/= n (aref depth dst)) (return-from project-rest homes)))))
          (:car (setf width (max width (1+ i))))
          (otherwise (return-from project-rest homes)))))
    (when (or (> width prefix) (> (+ homes width) egcl.abi::+home-limit+))
      (return-from project-rest homes))
    (dolist (home members)
      (dolist (op (aref writes home))
        (unless (and (member (second op) '(:copy :cdr)) (aref depth (fourth op)))
          (return-from project-rest homes))))
    (dolist (home members)
      (dolist (op (aref reads home))
        (setf (gethash op edits)
              (when (eq (second op) :car)
                (list (list (first op) :copy (third op) (+ homes (aref depth home))))))))
    ;; BIND-VALUES consumes the packet and pads missing arguments with NIL.
    (dolist (op (cdr packet)) (setf (gethash op edits) nil))
    (setf (gethash (car packet) edits)
          (list (list* (caar packet) :bind-values
                       (loop for i below width collect (+ homes i)))))
    (+ homes width)))

(defun immutable-definition (home writes)
  (let ((defs (aref writes home)))
    (and (null (cdr defs)) (car defs))))

(defun constant-index (home writes)
  (loop for op = (immutable-definition home writes) do
    (case (second op)
      (:constant (return (fourth op)))
      (:copy (setf home (fourth op)))
      (otherwise (return nil)))))

(defun fixed-vector-width (origin writes)
  (let ((mode (fourth origin)))
    (if (eq mode :elements)
        (length (cddddr origin))
        (when (member mode '(:fill :string :bits :octets :u16s))
          (let ((width (constant-index (fifth origin) writes))
                (initial (sixth origin)))
            (and width (<= 0 width 1024)
                 (case mode
                   (:fill t)
                   (:string (eq :character (second (immutable-definition initial writes))))
                   (otherwise
                    (let ((n (constant-index initial writes)))
                      (and n (<= 0 n (ecase mode (:bits 1) (:octets 255) (:u16s 65535)))))))
                 width))))))

(defun project-immutable-fields (origin reads writes edits)
  ;; Follow the complete alias family before committing any edit. A
  ;; returned alias, store, unknown call or possible bounds error keeps
  ;; the allocation and every checked access intact.
  (let* ((pair (eq (second origin) :cons))
         (mode (unless pair (fourth origin)))
         (width (if pair 2 (fixed-vector-width origin writes)))
         (elements (if pair (cdddr origin) (cddddr origin)))
         (pending (list (third origin))) (drop (list origin)) replacements)
    (unless (and width (immutable-definition (third origin) writes)
                 (every (lambda (h) (immutable-definition h writes)) elements))
      (return-from project-immutable-fields nil))
    (loop while pending for home = (pop pending) do
      (dolist (op (aref reads home))
        (case (second op)
          (:copy
           (unless (immutable-definition (third op) writes)
             (return-from project-immutable-fields nil))
           (push op drop)
           (push (third op) pending))
          ((:car :cdr)
           (unless pair (return-from project-immutable-fields nil))
           (push (cons op (list (first op) :copy (third op)
                                (if (eq (second op) :car) (fourth origin) (fifth origin))))
                 replacements))
          ((:aref :svref :char :schar)
           (when pair (return-from project-immutable-fields nil))
           (let ((i (constant-index (fifth op) writes)))
             (unless (and (= home (fourth op)) i (<= 0 i) (< i width)
                          (case (second op)
                            (:svref (member mode '(:elements :fill)))
                            ((:char :schar) (eq mode :string))
                            (:aref t)))
               (return-from project-immutable-fields nil))
             (push (cons op (list (first op) :copy (third op) (if (eq mode :elements) (nth i elements) (sixth origin))))
                   replacements)))
          (:array-size
           (when pair (return-from project-immutable-fields nil))
           (push (cons op (list (first op) :constant (third op) width)) replacements))
          (otherwise (return-from project-immutable-fields nil)))))
    (dolist (op drop) (setf (gethash op edits) nil))
    (dolist (edit replacements) (setf (gethash (car edit) edits) (list (cdr edit))))
    t))

(defun local-rest-site (root packet reads)
  ;; Only the private entry builder is omitted from READS. Follow every
  ;; possible copy of the spine, including DOLIST's loop-carried cursor.
  ;; A CAR is an incoming argument, never one of our fresh pairs.
  (let ((seen (make-array (length reads) :initial-element nil))
        (pending (list root)))
    (loop while pending for h = (pop pending) do
      (unless (aref seen h)
        (setf (aref seen h) t)
        (dolist (op (aref reads h))
          (case (second op)
            ((:copy :cdr) (push (third op) pending))
            ((:car :branch-nil))
            (:tag-test
             (unless (and (= (fourth op) h) (/= (fifth op) h))
               (return-from local-rest-site nil)))
            (:vector-call
             ;; Alternate array arm of the built-in LENGTH lowering.
             (unless (egcl.abi::vector-length-mode-p (fourth op))
               (return-from local-rest-site nil)))
            (otherwise (return-from local-rest-site nil))))))
    (first (find :cons packet :key #'second))))

(defun forwarded-rest-only-p (root sites reads writes)
  ;; The cursor handed to FORWARD-REST is a fresh private copy. Stop
  ;; there: its slow path destructively advances only that private cursor.
  ;; Reject even a single alternate definition or non-copy observation.
  (let ((pending (list root)) (remaining sites))
    (loop while pending for home = (pop pending) do
      (dolist (op (aref reads home))
        (unless (eq (second op) :copy) (return-from forwarded-rest-only-p nil))
        (let ((site (assoc (third op) remaining)) (defs (aref writes (third op))))
          (cond (site (setf remaining (remove site remaining)))
                ((and (eq (car defs) op) (null (cdr defs))) (push (third op) pending))
                (t (return-from forwarded-rest-only-p nil))))))
    (null remaining)))

(defun map-core-homes (instruction home)
  ;; Rebuild the operand spine since the source can share tails.
  (let ((roles (egcl.abi::core-contract-roles
                (egcl.abi::core-contract (second instruction)))))
    (setf (cddr instruction)
          (loop for arg in (cddr instruction) for role = (car roles)
                unless (member role '(:inputs :outputs :parameters)) do (pop roles)
                collect (case role
                          ((:dst :src :out :inputs :outputs) (funcall home arg))
                          (:out-list (mapcar home arg))
                          (otherwise arg))))))

(defun peel-rest-argument (ops arity sites)
  ;; Reserve one optional positional home before the tagged count.
  ;; The ordinary ranged entry roots it across calls, including callbacks.
  (let ((edits (make-hash-table :test 'eq))
        (id 0) (argument (1- arity)))
    (flet ((shift (h) (if (< h argument) h (1+ h))))
      (dolist (op ops)
        (setf id (max id (first op)))
        (map-core-homes op #'shift))
      ;; The total argument count includes the required prefix. Its
      ;; tagged value distinguishes a single NIL from no argument.
      (loop for (cursor guard slow single arg start) in sites
            for tmp = (third (car guard)) do
        ;; On the slow path a nonempty suffix means at least two
        ;; arguments. Seed the packet with the peeled argument instead
        ;; of rebuilding and then traversing the first cons.
        (let ((empty (gensym)) (ready (gensym)))
          (setf (gethash start edits)
                (list (list (incf id) :branch-nil (shift cursor) empty)
                      (list (incf id) :save-values argument)
                      (list (incf id) :jump ready)
                      (list (incf id) :label empty)
                      start (list (incf id) :label ready))))
        (dolist (op guard) (setf (gethash op edits) nil))
        (setf (gethash (car guard) edits)
              (list (list (incf id) :constant tmp arity)
                    (list (incf id) :branch-eq arity tmp single)
                    (list (incf id) :jump slow)
                    (list (incf id) :label single)
                    (list (incf id) :copy (shift arg) argument)))))
    (loop for op in ops append (gethash op edits (list op)))))

(defun eliminate-temporaries (ops homes id arity pairs root packet &optional (depth 0) vectors local-rest forwards)
  (let ((reads (make-array homes :initial-element nil))
        (writes (make-array homes :initial-element nil))
        (edits (make-hash-table :test 'eq)))
    ;; Arguments have an implicit incoming definition. Ignore only the
    ;; private rest construction loop, whose output is the suffix root.
    (dotimes (i arity) (push '(nil :argument) (aref writes i)))
    ;; Walk the operand roles in place. Building decoded lists for
    ;; every instruction costs time even when all candidates escape.
    (let ((begin (car (last packet))) (end (car packet)) skipping)
      (dolist (op ops)
        (when (eq op begin) (setf skipping t))
        (unless skipping
          (case (second op)
            ((:copy :car :cdr)
             (push op (aref writes (third op)))
             (push op (aref reads (fourth op))))
            (otherwise
             (let ((roles (egcl.abi::core-contract-roles (egcl.abi::core-contract (second op)))))
               (dolist (arg (cddr op))
                 (case (car roles)
                   ((:src :inputs) (push op (aref reads arg)))
                   ((:dst :out :outputs) (push op (aref writes arg))))
                 (unless (member (car roles) '(:inputs :outputs :parameters)) (pop roles)))))))
        (when (eq op end) (setf skipping nil))))
    ;; Peel outer containers before analyzing their children. Reindex
    ;; rewritten uses so a surviving child can never be dropped. Bound
    ;; analysis cost and exclude loop-carried definitions and rest packets.
    (when (and (or vectors (cdr pairs)) (< depth 4) (not root)
               ;; The resident compiler leaves a trailing implicit exit.
               (loop for (op . more) on ops always
                 (or (not (eq :label (second op)))
                     (and (eq :return-saved (second (car more))) (null (cdr more))))))
      (dolist (op ops)
        (when (member (second op) '(:vector-call :cons))
          (project-immutable-fields op reads writes edits)))
      (when (plusp (hash-table-count edits))
        (return-from eliminate-temporaries
          (eliminate-temporaries
           (loop for op in ops append (gethash op edits (list op)))
           homes id arity pairs root packet (1+ depth) vectors))))
    (when (and forwards (< homes egcl.abi::+home-limit+)
               (not (aref writes root))
               (forwarded-rest-only-p root forwards reads writes))
      (return-from eliminate-temporaries
        (values (peel-rest-argument ops arity forwards)
                (1+ homes) nil t)))
    (when root
      (unless (aref writes root)
        (setf homes (project-rest root packet (max 0 (- 6 (1- arity))) reads writes edits homes)))
      (push '(nil :rest) (aref writes root)))
    (when pairs (setf homes (project-pairs ops pairs reads writes edits homes id)))
    (values (if (zerop (hash-table-count edits)) ops
                (loop for op in ops append
                      (multiple-value-bind (replacement present) (gethash op edits)
                        (if present replacement (list op)))))
            homes
            (when (and local-rest root (not (gethash (car packet) edits)))
              (local-rest-site root packet reads)))))

(defun group-special-bindings (ops)
  ;; Run after direct exits have acquired their restores, before home
  ;; reuse. The only instructions we can move ahead of a bind are the
  ;; next binding's symbol load and optional copy into a fresh LET* home.
  ;; In particular a special read, a checked initializer or a label ends
  ;; the group. Keep the last bind's ID at the new transfer point.
  (let ((out nil))
    (loop while ops do
      (let ((op (pop ops)))
        (case (second op)
          (:bind-symbol
           (let ((inputs (list (fourth op) (third op))))
             (loop repeat (1- (floor egcl.abi::+progv-list-limit+ 2)) do
               (let* ((copy (when (eq (second (car ops)) :copy) (car ops)))
                      (tail (if copy (cdr ops) ops))
                      (symbol (car tail)) (bind (second tail)))
                 (unless (and (eq (second symbol) :symbol)
                              (eq (second bind) :bind-symbol)
                              (eql (third symbol) (third bind))
                              (or (not copy) (eql (third copy) (fourth bind))))
                   (return))
                 (when copy (push copy out))
                 (push symbol out)
                 (push (third bind) inputs)
                 (push (fourth bind) inputs)
                 (setf ops (cddr tail) op bind)))
             (push (if (cddr inputs) (list* (first op) :bind-symbols (nreverse inputs)) op) out)))
          (:unbind-special
           (let ((n 1))
             (loop while (eq (second (car ops)) :unbind-special) do
               (pop ops) (incf n))
             (push (if (= n 1) op (list (first op) :unbind-specials n)) out)))
          (otherwise (push op out)))))
    (nreverse out)))

(defun current-binding-run (s env vars bindings decls)
  ;; Only plain, globally special references. A lexical variable or
  ;; symbol macro can supply a different value even with the same name.
  (loop for binding in bindings
        for name = (and (consp binding) (car binding))
        for place = (cdr (assoc name vars))
        with seen = nil
        repeat egcl.abi::+progv-list-limit+
        while (and name (symbolp name) (consp (cdr binding)) (null (cddr binding))
                   (eq name (second binding)) (globally-special-p s name)
                   (member (second (variable-entry env name)) '(nil :special))
                   (or (not place) (and (consp place) (eq (first place) :special)))
                   (not (some (lambda (decl) (member name (cdr decl))) decls))
                   (not (member name seen)))
        do (push name seen)
        finally (return (nreverse seen))))

(defun lift-flet-captures (core count)
  ;; Before home packing, each imported cell has a private home. Only
  ;; its CAR can be replaced by an argument. Reject writes, nested
  ;; captures, and nonlocal control tokens.
  (let* ((arity (core-function-arity core))
         (ops (core-function-operations core))
         (homes (core-function-homes core))
         (slots nil) (reads nil))
    (unless (and (not (core-function-minimum core)) (not (core-function-rest-p core))
                 (<= (+ arity count) 6) (eq :environment (second (first ops))))
      (return-from lift-flet-captures nil))
    (pop ops)
    (dotimes (i count)
      (let ((load (pop ops)))
        (unless (and (eq :car (second load)) (eql arity (fourth load)))
          (return-from lift-flet-captures nil))
        (push (cons (third load) (+ arity i)) slots))
      (when (< (1+ i) count)
        (unless (equal (cdr (pop ops)) (list :cdr arity arity))
          (return-from lift-flet-captures nil))))
    (dolist (op ops)
      (let ((inputs (egcl.abi::decode-operands (egcl.abi::core-contract (second op))
                                                (cddr op) homes)))
        (dolist (input inputs)
          (let ((slot (assoc input slots)))
            (when slot
              (unless (eq :car (second op)) (return-from lift-flet-captures nil))
              (push (cons op (cdr slot)) reads))))))
    ;; Reuse the environment home for the first hidden argument.
    (flet ((shift (h) (if (< h arity) h (+ h (1- count)))))
      (dolist (op ops) (map-core-homes op #'shift))
      (dolist (type (core-function-types core)) (setf (car type) (shift (car type))))
      (setf (core-function-homes core) (shift homes)))
    (loop for (op . arg) in reads do (setf (cdr op) (list :copy (third op) arg)))
    (setf (core-function-arity core) (+ arity count)
          (core-function-operations core) ops)
    t))

(defun direct-flet-calls (body home sources cells arity)
  ;; Each lexical read is a distinct reference until FINISH-LEXICALS.
  ;; An escaped designator, a shared capture or any assignment retains
  ;; the original closure, including its aliasing and identity.
  (let ((args (loop for source in sources collect (car (rassoc source cells))))
        (calls nil) (refs nil))
    (when (or (assoc home cells) (member nil args)) (return-from direct-flet-calls nil))
    (dolist (op body)
      (case (second op)
        (:fetch (when (eql home (cdr (third op))) (push (third op) refs)))
        (:update-cell (when (member (third op) args) (return-from direct-flet-calls nil)))
        ((:invoke :save-invoke)
         (let ((fn (fourth op)))
           (when (and (consp fn) (eql (cdr fn) home))
             (unless (= arity (length (cddddr op))) (return-from direct-flet-calls nil))
             (push op calls))))))
    (when (and calls (= (length refs) (length calls))
               (every (lambda (ref) (find ref calls :key #'fourth :test #'eq)) refs)
               (loop for source in sources always
                 (= 1 (count-if (lambda (op) (and (eq (second op) :cons)
                                                  (eql (fourth op) source))) body))))
      (values calls args))))

(defun array-reader-helper (s name)
  (let ((package (world-vector-package (session-world s))))
    (when package
      (cond ((eq name (standard-name s "ARRAY-TOTAL-SIZE")) (intern "%MD-TOTAL-SIZE" package))
            ((eq name (standard-name s "ROW-MAJOR-AREF")) (intern "%MD-ROW-MAJOR-AREF" package))))))

(defun debug-statements (body entry)
  ;; Probe the original body forms, never the LETs added for inspection.
  ;; Leave each result in its original context, including multiple values.
  (destructuring-bind (source index file) *debug-forms*
    (declare (ignore index))
    (let ((point (find-symbol "%DEBUG-POINT" "EGCL-PORTS")) (out nil))
      (dolist (form body (nreverse out))
        (when (if (consp form) (gethash form source) (and entry (null out)))
          (let ((site (list (incf (second *debug-forms*)) file
                            (and file (consp form) (debug-source-line form))
                            (and (consp form) (symbolp (car form)) (car form))
                            (and file (consp form) (debug-source-column form)))))
            (push (list point (list 'quote site)) out)))
        (push form out)))))

(defun debug-scope-body (marker scope raw specials body)
  ;; Only DEBUG 3 DEFUNs introduce MARKER. Its scope includes the
  ;; parameters. Inner scopes add only their own visible bindings.
  ;; A reader shares lexical cells with SETQ and lives for this body's
  ;; extent. A SPECIAL declaration can hide an outer lexical variable.
  (let* ((stack (find-symbol "*FRAME-LOCALS*" "EGCL-PORTS"))
         (entry (assoc marker raw))
         (hidden (remove stack specials))
         (names (loop for (var . home) in (if entry scope raw)
                      when (and (integerp home) (symbol-package var)
                                (not (eq var marker))
                                (eql home (cdr (assoc var scope))))
                        collect var)))
    (when (and *debug-forms* (not (assoc stack raw)))
      (setf body (debug-statements body entry)))
    (if (or entry names hidden)
        `((let (,@(when entry
                    (let ((control (find-symbol "*STEP-CONTROL*" "EGCL-PORTS"))
                          (locations (find-symbol "*FRAME-LOCATIONS*" "EGCL-PORTS")))
                      `((,control (or ,control (cons nil nil)))
                        (,locations (cons (cons ,marker nil) ,locations)))))
                (,stack (,marker ,marker ',names ',hidden
                                 (function (lambda () (list ,@names))))))
            ,@body))
        body)))

;;; Reusing pure expressions in loops. (TRUNCATE A B) in a loop that
;;; writes neither A nor B has one value, but computing it before the loop
;;; could signal an error that the program does not. Compute it where it
;;; stands, the first time only, and keep the value. Both tiers share this
;;; Core, so recovery needs no special case.

(defvar *reuse-loop-values* t "Compute costly invariant expressions once per loop.")

;; Standard functions whose value depends only on their arguments, when
;; those are numbers or characters, with a rough cost. Results are
;; numbers, characters or booleans, so a kept value has no identity. Only
;; the length and total size of a simple array are fixed. (:SHAPE . COST)
;; functions take a variable, and their values are kept only while it
;; holds a simple vector.
(defparameter *pure-functions*
  (let ((table (make-hash-table :test 'equal)))
    (loop for (cost . names) in
          '((4 "/" "TRUNCATE" "FLOOR" "CEILING" "ROUND" "MOD" "REM" "GCD" "LCM" "ISQRT"
             "FTRUNCATE" "FFLOOR" "FCEILING" "FROUND" "EXPT" "SQRT" "EXP" "LOG" "SIN" "COS" "TAN"
             "ASIN" "ACOS" "ATAN" "SINH" "COSH" "TANH" "ASINH" "ACOSH" "ATANH" "CIS" "PHASE"
             "RATIONAL" "RATIONALIZE" "NUMERATOR" "DENOMINATOR" "COMPLEX" "CONJUGATE" "SIGNUM"
             "FLOAT" "SCALE-FLOAT" "FLOAT-SIGN" "CHAR-UPCASE" "CHAR-DOWNCASE" "DIGIT-CHAR-P"
             "DIGIT-CHAR" "ALPHA-CHAR-P" "ALPHANUMERICP" "UPPER-CASE-P" "LOWER-CASE-P" "BOTH-CASE-P")
            (3 "*" "ASH" "LOGCOUNT" "INTEGER-LENGTH" "REALPART" "IMAGPART")
            (1 "+" "-" "1+" "1-" "ABS" "MIN" "MAX" "LOGAND" "LOGIOR" "LOGXOR" "LOGNOT" "LOGEQV"
             "LOGNAND" "LOGNOR" "LOGANDC1" "LOGANDC2" "LOGORC1" "LOGORC2" "LOGTEST" "LOGBITP"
             "CHAR-CODE" "CODE-CHAR" "=" "/=" "<" ">" "<=" ">=" "ZEROP" "PLUSP" "MINUSP" "EVENP" "ODDP")
            ((:shape . 4) "LENGTH" "ARRAY-TOTAL-SIZE"))
          do (dolist (name names) (setf (gethash name table) cost)))
    table))

(defun pure-value-cost (s form vars env)
  "The rough cost of FORM when it is pure, else NIL. The second value lists
variables that must hold simple vectors."
  (let ((cl (world-cl-package (session-world s))) (total 0) (simple nil))
    (labels ((variable-p (x)
               ;; An inherited variable is a thunk. Its reads are checked
               ;; in the final operations.
               (and x (symbolp x)
                    (let ((place (cdr (assoc x vars)))) (or (integerp place) (functionp place)))))
             (walk (x)
               (cond ((or (numberp x) (characterp x)) t)
                     ((symbolp x) (variable-p x))
                     ((consp x)
                      (let* ((name (car x))
                             (cost (and name (symbolp name)
                                        ;; A host may spell + with its own symbol.
                                        (eq name (find-symbol (symbol-name name) cl))
                                        (not (member name (environment-notinline env)))
                                        (not (member name (environment-shadowed env)))
                                        (gethash (symbol-name name) *pure-functions*))))
                        (cond ((null cost) nil)
                              ((consp cost)
                               (when (and (consp (cdr x)) (null (cddr x)) (variable-p (second x)))
                                 (incf total (cdr cost))
                                 (pushnew (second x) simple)
                                 t))
                              ((consp (cdr x))
                               (incf total cost)
                               ;; A product by a literal is a shift or two.
                               (when (and (eql cost 3) (notevery #'consp (cdr x))
                                          (< (count-if-not #'numberp (cdr x)) 2)
                                          (string= (symbol-name name) "*"))
                                 (decf total 2))
                               (loop for tail = (cdr x) then (cdr tail)
                                     while (consp tail) always (walk (car tail))
                                     finally (return (null tail))))))))))
      (when (and (consp form) (walk form))
        (values total simple)))))

(defun core-labels (op)
  ;; Every label that OP can transfer to, in any operand position.
  (let ((labels nil))
    (labels ((walk (x)
               (cond ((consp x) (walk (car x)) (walk (cdr x)))
                     ((and x (symbolp x) (not (keywordp x))) (push x labels)))))
      (unless (member (second op) '(:label :literal :symbol :constant)) (walk (cddr op))))
    labels))

(defun reuse-loop-values (ops homes arity spans fresh truth)
  "Return new operations and the home count. Each span is
(FIRST LAST COST RESULTS . SIMPLE): the operation IDs of one pure
expression, its cost, the homes of its values and the homes that must hold
simple vectors. FRESH makes an operation ID and TRUTH an operation that
loads T into a home."
  (let* ((code (coerce ops 'simple-vector)) (n (length code))
         (reads (make-array n)) (writes (make-array n)) (targets (make-hash-table))
         (positions (make-hash-table)) (places (make-hash-table)) (loops nil) (chosen nil)
         (readers (make-array homes :initial-element nil))
         (writers (make-array homes :initial-element nil))
         (known (make-hash-table)))
    (dotimes (i n)
      (let ((op (aref code i)))
        (multiple-value-bind (in dst out)
            (egcl.abi::decode-operands (egcl.abi::core-contract (second op)) (cddr op) homes)
          (setf (aref reads i) in (aref writes i) (if dst (cons dst out) out)))
        (dolist (home (aref reads i)) (push i (svref readers home)))
        (dolist (home (aref writes i)) (push i (svref writers home)))
        (setf (gethash (first op) positions) i)
        (if (eq (second op) :label) (setf (gethash (third op) places) i)
            (dolist (label (core-labels op)) (push i (gethash label targets))))))
    (labels ((entered-within-p (start end &optional header)
               ;; No transfer from outside reaches a label inside. A loop
               ;; is entered only by falling through its header.
               (loop for i from start to end for op = (aref code i)
                     always (or (not (eq (second op) :label))
                                (loop for from in (gethash (third op) targets)
                                      always (or (<= start from end)
                                                 (and header (= i start) (> from end)))))))
             (pure-p (op start end sized several)
               ;; List what may appear. A variable that some closure sets
               ;; is read from memory by :CAR, which is not here.
               (and (or (member (second op)
                                '(:copy :constant :nil :symbol :literal :character
                                  :fixnum-test :tag-test :char-code :code-char
                                  :add :sub :logand :logior :logxor :ash-right :try-ash
                                  :divide-immediate :bit-measure :fixnum-divide :real-compare
                                  :rational-product :integer-product :rational-divide
                                  :rational-numerator :rational-denominator
                                  :single-bits :bits-single :double-low :double-high :words-double
                                  :make-complex :complex-real :complex-imag
                                  :label :jump :branch-nil :branch-eq :branch-real-ge :exit-ge :exit-lt
                                  :call :numeric-failure))
                        ;; The packet of a call for several values.
                        (and several (member (second op) '(:save-call :save-values :bind-values)))
                        ;; LENGTH walks a list, but only a vector's is kept.
                        (and sized (or (member (second op) '(:array-size :cdr :poll))
                                       (and (eq (second op) :vector-call)
                                            (egcl.abi::vector-length-mode-p (fourth op))))))
                    (loop for label in (core-labels op)
                          for at = (gethash label places)
                          always (and at (<= start at end)))))
             (leading-length-p (start end)
               ;; T2 hoists a leading test against an argument's length by
               ;; itself on x86-64, and proves the bounds with it.
               (let ((first (aref code start)))
                 (and (eq egcl.abi::*machine-target* :x64) (eq (second first) :copy)
                      (< (fourth first) arity) (< (1+ end) n)
                      (eq (second (aref code (1+ end))) :branch-real-ge)
                      (loop for i downfrom (1- start) to (max 0 (- start 2))
                            thereis (eq (second (aref code i)) :poll)))))
             (terminal-p (op)
               (member (second op) '(:jump :return :return-saved :forward-call :numeric-failure
                                     :throw :return-from :go)))
             (always-passes-p (region by use)
               ;; Every path from the loop header to USE runs BY first.
               (let ((seen (make-array n :element-type 'bit :initial-element 0))
                     (work (list (car region))))
                 (loop while work
                       for i = (pop work)
                       do (when (and (<= (car region) i (cdr region)) (zerop (aref seen i)))
                            (setf (aref seen i) 1)
                            (when (= i use) (return nil))
                            (unless (= i by)
                              (let ((op (aref code i)))
                                (dolist (label (core-labels op))
                                  (let ((at (gethash label places))) (when at (push at work))))
                                (unless (terminal-p op) (push (1+ i) work)))))
                       finally (return t))))
             (same-each-time-p (home region use)
               ;; HOME has one value whenever this loop reaches USE. Either
               ;; the loop never writes it, or one pure operation or
               ;; expression of such values does, on every path to USE.
               ;; That writer comes first, so this recursion ends. The
               ;; second value lists homes that must hold simple vectors.
               (let ((at (loop for i in (svref writers home)
                               when (<= (car region) i (cdr region)) collect i)))
                 (if (null at) (values t nil)
                     (let ((value (gethash home known)))
                       (destructuring-bind (start end inputs simple)
                           (cond (value (list (first value) (second value) (fourth value) (fifth value)))
                                 ((and (null (cdr at))
                                       (not (member (second (aref code (car at)))
                                                    '(:call :numeric-failure :label)))
                                       (pure-p (aref code (car at)) (car at) (car at) nil nil))
                                  (list (car at) (car at) (aref reads (car at)) nil))
                                 (t '(nil nil nil nil)))
                         (when (and start (<= (car region) start) (<= end (cdr region))
                                    (always-passes-p region start use))
                           (multiple-value-bind (same more) (same-inputs-p inputs region start)
                             (when same (values t (union simple more))))))))))
             (same-inputs-p (inputs region use)
               (let ((simple nil))
                 (dolist (home inputs (values t simple))
                   (multiple-value-bind (same more) (same-each-time-p home region use)
                     (unless same (return nil))
                     (setf simple (union more simple))))))
             (inside-loop-p (start end)
               (some (lambda (region) (and (<= (car region) start) (<= end (cdr region)))) loops))
             (only-within-p (positions start end)
               (every (lambda (i) (<= start i end)) positions)))
      (loop for i below n for op = (aref code i)
            for sources = (when (eq (second op) :label) (gethash (third op) targets))
            when (and sources (plusp i) (every (lambda (from) (> from i)) sources)
                      (not (terminal-p (aref code (1- i))))
                      (entered-within-p i (reduce #'max sources) t))
              do (push (cons i (reduce #'max sources)) loops))
      ;; Outer loops start first, and the longest wait is the best.
      (setf loops (nreverse loops))
      (when loops
        ;; Find the expressions that depend only on their inputs.
        (loop for (first last cost results . simple) in spans
              for start = (gethash first positions) for end = (gethash last positions)
              when (and start end (<= start end)
                        ;; Most spans are in no loop.
                        (inside-loop-p start end)
                        (loop for i from start to end
                              always (pure-p (aref code i) start end simple t))
                        (entered-within-p start end))
                do (let* ((inside (remove-duplicates
                                   (loop for i from start to end append (aref writes i))))
                          (inputs (remove-duplicates
                                   (loop for i from start to end
                                         append (set-difference (aref reads i) inside)))))
                     (when (and (subsetp results inside) (null (intersection simple inside))
                                ;; Nothing else sees the temporaries or
                                ;; writes any home of the expression.
                                (loop for home in inside
                                      always (and (only-within-p (svref writers home) start end)
                                                  (or (member home results)
                                                      (only-within-p (svref readers home) start end)))))
                       (dolist (home results)
                         (setf (gethash home known) (list start end cost inputs simple))))))
        (loop for (first nil cost results) in spans
              for value = (gethash (car results) known)
              when (and value (>= cost 3) (eql (first value) (gethash first positions))
                        (< (length chosen) 16)
                        (notany (lambda (c) (<= (second c) (first value) (third c))) chosen))
                do (destructuring-bind (start end cost inputs simple) value
                     (declare (ignore cost))
                     (unless (and simple (leading-length-p start end))
                       (dolist (region loops)
                         (when (and (<= (car region) start) (<= end (cdr region)))
                           (multiple-value-bind (same more) (same-inputs-p inputs region start)
                             (when same
                               (push (list (car region) start end results (union simple more)) chosen)
                               (return))))))))))
    (if (null chosen) (values ops homes)
        (let ((before (make-hash-table)) (after (make-hash-table)))
          (loop for (head start end results simple) in (reverse chosen)
                for pending = homes for done = (gensym "REUSE") do
                  (incf homes)
                  (flet ((new (&rest op) (cons (funcall fresh) op)))
                    ;; An initial fixnum keeps the merged value's type.
                    (setf (gethash head before)
                          (append (gethash head before)
                                  (loop for home in results collect (new :constant home 0))
                                  (list (new :constant pending 1)))
                          (gethash start before) (list (new :branch-nil pending done))
                          (gethash end after)
                          (append (when simple
                                    (let ((true homes) (test (1+ homes)))
                                      (incf homes 2)
                                      (cons (funcall truth true)
                                            (loop for home in simple
                                                  collect (new :tag-test test home true :heap)
                                                  collect (new :branch-nil test done)))))
                                  (list (new :nil pending) (new :label done))))))
          (values (loop for i below n
                        append (gethash i before) collect (aref code i) append (gethash i after))
                  homes)))))

(defun lower-seed (s definition slots &key primitive-slot lift nested helper-slot resolve-symbols defer-pack local-links
                                      outer-vars outer-blocks outer-tags local-name file-body generic-entry)
  "SLOTS is an alist or an interning function returning a (name . index) pair."
  (destructuring-bind (kind name args &rest body) definition
    (setf body (definition-body body))
    (let* ((macro-p (eq kind (standard-name s "DEFMACRO")))
           (aux (unless macro-p (member '&aux args)))
           (before-aux (if aux (ldiff args aux) args))
           (keys (unless macro-p (member '&key before-aux)))
           (params (if keys (ldiff before-aux keys) before-aux))
           (rest-tail (unless macro-p (member '&rest params)))
           (positional (if rest-tail (ldiff params rest-tail) params))
           (marker (unless macro-p (member '&optional positional)))
           (required (if marker (ldiff positional marker) positional))
           (minimum (and (or keys rest-tail (cdr marker)) (length required)))
           ;; A ranged entry adds a tagged count after the positional homes.
           (arity (cond (macro-p 2) (minimum (+ 1 minimum (length (cdr marker)))) (t (length required))))
           (next arity) (id 0) (ops nil) (types nil) (blocks nil) (tags nil) (targets nil)
           (environment-home (when nested (prog1 next (incf next))))
           (debug-scope (and lift (not nested) (world-resident (session-world s))
                             (find-package "EGCL-PORTS")
                             (find-symbol "%DEBUG-SCOPE" "EGCL-PORTS")))
           (captures nil) (cells nil) (local-bodies nil)
           (pairs nil) (vectors nil) (rest-home nil) (rest-ops nil) (rest-site nil) (forwards nil)
           (trip-tests nil) (active-counters nil) (check-labels nil)
           (library (world-vector-package (session-world s)))
           (hashes (world-hash-package (session-world s)))
           (streams (world-stream-package (session-world s)))
           (diagnostic (when (world-condition-package (session-world s))
                         (condition-symbol s "%WRITE-DIAGNOSTIC")))
           (sequences (world-sequence-package (session-world s)))
           (packages (world-package-library (session-world s)))
           (primitives (lookup-package (session-world s) "EGCL-PRIM"))
           (pinned-index (find-symbol "PINNED-SYMBOL-INDEX" primitives))
           (float-control (find-symbol "FLOAT-CONTROL" primitives))
           (float-sqrt (find-symbol "TRY-FLOAT-SQRT" primitives))
           (foreign-operation (find-symbol "FOREIGN-OPERATION" primitives))
           (atomic-operation (find-symbol "ATOMIC-OPERATION" primitives))
           (socket-operation (find-symbol "SOCKET-OPERATION" primitives))
           (request-gc (find-symbol "REQUEST-GC" primitives))
           (weak-reference (find-symbol "WEAK-REFERENCE" primitives))
           (closure-capture (find-symbol "CLOSURE-CAPTURE" primitives))
           (copy-instance (find-symbol "COPY-INSTANCE" primitives))
           (crypto-block (find-symbol "CRYPTO-BLOCK" primitives))
           (inflate (find-symbol "INFLATE" primitives))
           (clock (find-symbol "CLOCK" primitives))
           (alist-op (and sequences (intern "%TRY-ALIST" sequences)))
           (slice-op (find-symbol "TRY-STRING-SLICE" primitives))
           (buffer-op (find-symbol "TRY-STREAM-CHAR" primitives))
           (copy-octets (find-symbol "COPY-OCTETS" primitives))
           (make-packed (find-symbol "MAKE-PACKED-VECTOR" primitives))
           (packed-kind (find-symbol "PACKED-VECTOR-KIND" primitives))
           (make-base-string (find-symbol "MAKE-BASE-STRING" primitives))
           (base-storage (find-symbol "BASE-STRING-STORAGE-P" primitives))
           (copy-characters (find-symbol "COPY-CHARACTERS" primitives))
           (hash-characters (find-symbol "HASH-CHARACTERS" primitives))
           (equal-octets (find-symbol "EQUAL-OCTETS" primitives))
           (equal-characters (find-symbol "EQUAL-CHARACTERS" primitives))
           (text-ops (remove nil (list (when streams (intern "%TEXT-OP" streams))
                                       (when packages (intern "%TEXT-OP" packages)))))
           ;; The thread primitive is private to the package and hash
           ;; table libraries; synchronized tables lock through it.
           (thread-ops (remove nil (list (when packages (intern "%THREAD-OP" packages))
                                         (when hashes (intern "%THREAD-OP" hashes)))))
           (run-worker (intern "%CALL-ON-WORKER" primitives))
           (adler (find-symbol "ADLER32-BLOCK" primitives))
           (installer (find-symbol "INSTALL-CODE" primitives))
           (new-symbol (when packages (intern "%NEW-SYMBOL" packages)))
           (groups (lowering-operators s pinned-index))
           (numeric-primitives (operator-groups-numeric-primitives groups))
           (require-ops (operator-groups-require-ops groups))
           (env-ops (operator-groups-env-ops groups))
           (cell-ops (operator-groups-cell-ops groups))
           (key-ops (operator-groups-key-ops groups))
           (vector-functions (operator-groups-vector-functions groups))
           (array-operators (operator-groups-array-operators groups))
           (control-operators (operator-groups-control-operators groups))
           (double-arrays nil) (notinline nil) (tail-calls nil) (spans nil)
           ;; Not for COMPILE-FILE: FASLs do not keep source forms.
           (source-conses (or *core-source-conses*
                              (when (and (world-resident (session-world s)) (not file-body))
                                (source-cons-set definition))))
           ;; Expanded form -> the source form it came from.
           (origins (when source-conses (make-hash-table :test 'eq)))
           (source-marks nil) (current-source nil) (debug-locals nil)
           (env (checked-environment s *source-environment*)))
      (unless (or macro-p (eq kind (standard-name s "DEFUN")))
        (error "Unsupported native definition ~S" kind))
      (labels
          ((emit (op &rest operands)
             (incf id)
             (when (and current-source (not (eq current-source (cdar source-marks))))
               (push (cons id current-source) source-marks))
             (push (list* id op operands) ops))
           (expand-source (form env &rest options)
             (let ((x (apply #'expand-for-core form env options)))
               (when (and origins (consp form) (consp x) (gethash form source-conses))
                 (setf (gethash x origins) form))
               x))
           (with-source (x thunk)
             (let ((form (and origins (consp x) (gethash x origins))))
               (if (and form (not (eq form current-source)))
                   (let ((outer current-source))
                     (setf current-source form)
                     (unwind-protect (funcall thunk) (setf current-source outer)))
                   (funcall thunk))))
           (new (op &rest operands)
             (let ((dst next))
               (incf next)
               (apply #'emit op dst operands)
               dst))
           ;; An inherited place is a thunk. Force it only for a free
           ;; reference, including one discovered in a grandchild.
           (resolve (place) (if (functionp place) (funcall place) place))
           (import-home (parent)
             (let ((source (resolve parent)))
               (or (cdr (assoc source captures))
                   (let ((dst (prog1 next (incf next))))
                     (push (cons source dst) captures)
                     dst))))
           (cell (home)
             (or (cdr (assoc home cells))
                 (let ((dst (prog1 next (incf next))))
                   (push (cons home dst) cells)
                   dst)))
           (inherit (place)
             (if (integerp place) (lambda () (cell place)) place))
           (lift-lambda (form vars &optional block-name flet-p binding)
             (unless lift (error "This compilation unit cannot register nested functions"))
             (let* ((*source-environment* env)
                    (bindings (loop for (var . place) in vars collect (cons var (inherit place))))
                    (defer (and flet-p helper-slot (member egcl.abi::*machine-target* '(:x64 :aarch64))))
                    (slot nil) (sources nil) (child nil) (internal nil) (install nil) (link nil))
               (multiple-value-setq (slot install link)
                     (funcall lift
                              (lambda (private-name)
                                (multiple-value-bind (core free labels)
                                    (let ((*core-source-conses* source-conses))
                                     (lower-seed s (list* (standard-name s "DEFUN") private-name (cdr form))
                                                slots :primitive-slot primitive-slot :lift lift :nested t :local-name block-name
                                                :defer-pack defer :local-links local-links
                                                :helper-slot helper-slot :resolve-symbols resolve-symbols :file-body file-body
                                                :outer-vars bindings :outer-blocks blocks :outer-tags tags))
                                  (setf sources free child core internal labels)
                                  (values core (and defer free))))))
               ;; Only the compiler initializes these private function homes.
               ;; Publish after lowering, so forward and recursive references
               ;; still use cells. A closure must keep its own environment.
               (when (and binding link (null sources) helper-slot (member egcl.abi::*machine-target* '(:x64 :aarch64)))
                 (push (cons binding link) local-links))
               (let ((prior ops) (fn (new :function slot)))
                 (if sources
                     (let ((data (constant nil)))
                       (dolist (home (reverse sources))
                         (setf data (new :cons home data)))
                       (emit :poll)
                       (let ((home (new :closure fn data)))
                         (when install
                           (push (list home slot sources child internal install (ldiff ops prior))
                                 local-bodies))
                         home))
                     fn))))
           ;; Delay the choice between home and cell until all uses have
           ;; been expanded. A read stays at its original evaluation point,
           ;; even if a later argument calls a writer through an alias.
           (lexical-value (home)
             (if (null lift) home
                 (let ((ref (cons :lexical home)))
                   (push (list nil :fetch ref) ops)
                   ref)))
           (operand (x) (if (and (consp x) (eq (car x) :lexical)) (cdr x) x))
           (finish-lexicals ()
             (let ((body (nreverse ops)))
               (loop for (home slot sources child internal install creation) in local-bodies do
                 (multiple-value-bind (calls args)
                     (direct-flet-calls body home sources cells (core-function-arity child))
                   (when (and calls (lift-flet-captures child (length sources)))
                     (setf body (remove-if (lambda (op) (member op creation)) body)
                           cells (remove-if (lambda (pair) (member (cdr pair) sources)) cells))
                     (dolist (call calls)
                       (setf (second call) (if (eq :invoke (second call)) :call :save-call)
                             (fourth call) slot
                             (cddddr call) (append (cddddr call) args)))))
                 (when internal (pack-local-homes child internal))
                 (funcall install))
               (setf ops nil captures (nreverse captures))
               (when captures
                 (emit :environment environment-home)
                 (loop for ((nil . dst) . more) on captures do
                   (emit :car dst environment-home)
                   (when more (emit :cdr environment-home environment-home))))
               (loop for op in body for (nil kind arg) = op do
                 (case kind
                   (:bind-cell
                    (let ((slot (cdr (assoc arg cells))))
                      (when slot (emit :cons slot arg (constant nil)))))
                   (:fetch
                    (let ((slot (cdr (assoc (cdr arg) cells))))
                      (when slot (setf (cdr arg) (new :car slot)))))
                   (:update-cell
                    (let ((slot (cdr (assoc arg cells))))
                      (when slot (emit :cell-store slot arg))))
                   (otherwise
                    (loop for tail on (cddr op) do (setf (car tail) (operand (car tail))))
                    (push op ops))))))
           (sequence-length (sequence)
             ;; The cursor is private. A user variable naming the original
             ;; list must still refer to its head after traversal.
             (let ((cursor (new :copy sequence))
                   (result (constant 0))
                   (array (gensym)) (head (gensym)) (done (gensym)))
               (emit :branch-nil (new :tag-test cursor (constant t) :list) array)
               (emit :label head)
               (emit :branch-nil cursor done)
               (emit :poll)
               (apply #'emit :cdr cursor (checked-operands :cdr (list cursor)))
               (emit :add result result (constant 1))
               (emit :jump head)
               (emit :label array)
               (let ((slot (and helper-slot diagnostic (member egcl.abi::*machine-target* '(:x64 :s390x :aarch64 :ppc64le :wasm64))
                                (slot-for (list (guard-error-name s :length))))))
                 (emit :vector-call result (if slot (cons :length (cdr slot)) :length) cursor))
               (emit :label done)
               result))
           (vector-call (mode forms vars)
             (let ((homes (inputs forms vars)))
               (if (eq mode :elements)
                   (progn (setf vectors t) (emit :poll) (apply #'new :vector-call mode homes))
                   (apply #'checked-access mode homes))))
           (checked-operands (op homes)
             (let ((failure (and helper-slot diagnostic (slot-for (list (guard-error-name s op))))))
               (if failure (append homes (list (cdr failure))) homes)))
           (checked-access (op &rest homes)
             (apply #'new op (checked-operands op homes)))
           (compare-branch (a b target)
             (apply #'emit :branch-real-ge (checked-operands :branch-real-ge (list a b target))))
           (library-call (name homes)
             (let ((slot (and library (slot-for (list (intern name library))))))
               (unless slot (error "Missing vector library for ~A" name))
               (apply #'new :call (cdr slot) homes)))
           (bit-access (name homes storep)
             ;; HOMES are in evaluation order. Even on a miss, the array,
             ;; subscripts and stored value have already been evaluated once.
             (let ((args (if storep (cons (car (last homes)) (butlast homes)) homes)))
               (if (/= (length homes) (if storep 3 2))
                   (library-call name args)
                   (let ((miss (gensym)) (done (gensym)) (dst next))
                     (incf next)
                     ;; Both BIT and SBIT accept a simple vector of bits.
                     ;; AREF checks bounds and the stored value. Leave other
                     ;; representations and rank diagnostics to the library.
                     (emit :branch-nil (new :tag-test (first homes) (constant t) :simple-bit-vector) miss)
                     (emit :copy dst (apply #'checked-access (if storep :store :aref) homes))
                     (emit :jump done)
                     (emit :label miss)
                     (emit :copy dst (library-call name args))
                     (emit :label done)
                     dst))))
           (vector-dimension (size)
             ;; Accept an integer or a singleton list, after all argument
             ;; side effects. Leave the original argument home untouched.
             (let ((done (gensym)) (length (new :copy size)))
               (emit :branch-nil (new :tag-test size (constant t) :list) done)
               (new :vector-call :require size)
               (new :vector-call :require (new :tag-test (new :cdr size) (constant t) :null))
               (emit :car length size)
               (emit :label done)
               length))
           (make-array-call (args vars stringp)
             (when (null args)
               (return-from make-array-call
                 (named-call (list (standard-name s (if stringp "MAKE-STRING" "MAKE-ARRAY"))) vars nil)))
             (destructuring-bind (size &rest options) args
               (let ((keys nil) (forms nil) (mode (if stringp :string :fill)))
                 ;; For dynamic, duplicate or unknown keys, let the ordinary
                 ;; &KEY binder handle evaluation order, :ALLOW-OTHER-KEYS
                 ;; and errors at call time. No arguments have been emitted.
                 (loop for remaining on options by #'cddr
                       for key = (first remaining) for value = (second remaining) do
                   (unless (and (cdr remaining) (not (member key keys))
                                (or (not stringp) (member key '(:initial-element :element-type))))
                     (return-from make-array-call
                       (if stringp
                           (named-call (cons (standard-name s "MAKE-STRING") args) vars nil)
                           (library-call "%MAKE-ARRAY" (inputs args vars)))))
                   (push key keys)
                   (case key
                     ((:initial-element :initial-contents)
                      (when (and (member :initial-element keys) (member :initial-contents keys))
                        (error "Conflicting MAKE-ARRAY initializers"))
                      (push (cons key value) forms))
                     ((:adjustable :fill-pointer)
                      (when value (push (cons key value) forms)))
                     (:element-type
                      (when (and (consp value) (eq (first value) 'quote)
                                 (consp (cdr value)) (null (cddr value)))
                        (setf value (list 'quote (expand-derived-type s (second value) env))))
                      (cond ((equal value (list 'quote (standard-name s "CHARACTER")))
                             (setf mode :string))
                            ((and (not stringp) (or (equal value (list 'quote (standard-name s "BIT")))
                                                    (equal value '(quote (unsigned-byte 1)))))
                             (setf mode :bits))
                            ((and (not stringp) (equal value '(quote (unsigned-byte 8))))
                             (setf mode :octets))
                            ((and (not stringp) (equal value '(quote (unsigned-byte 16))))
                             (setf mode :u16s))
                            ((and (not stringp) (equal value '(quote (signed-byte 16))))
                             (setf mode :i16s))
                            ((and (not stringp) (equal value (list 'quote (standard-name s "DOUBLE-FLOAT"))))
                             (setf mode :doubles))
                            ((and (not stringp) (or (eq value t) (equal value '(quote t)))))
                            (t (setf mode :dynamic)
                               (push (cons key value) forms))))
                     ((:displaced-to :displaced-index-offset)
                      (push (cons key value) forms))
                     (otherwise
                      (return-from make-array-call
                        (library-call "%MAKE-ARRAY" (inputs args vars))))))
                 ;; Snapshot every dynamic argument in source order before allocating.
                 (let* ((ordered (reverse forms))
                        (args (inputs (cons size (mapcar #'cdr ordered)) vars))
                        (homes (pairlis (mapcar #'car ordered) (cdr args)))
                        (initial (or (cdr (assoc :initial-element homes))
                                     (constant (case mode ((:bits :octets :u16s :i16s) 0) (:doubles 0d0) (:string (code-char 0))))))
                        (contents (cdr (assoc :initial-contents homes)))
                        (fill (cdr (assoc :fill-pointer homes)))
                        (adjustable (cdr (assoc :adjustable homes))))
                   (when (and stringp (assoc :element-type homes))
                     (library-call "%CHECK-STRING-TYPE" (list (cdr (assoc :element-type homes)))))
                   (let* ((length (if (or stringp (integerp size)) (car args)
                                      (vector-dimension (car args))))
                          (storage
                            (cond
                              ((or (assoc :displaced-to homes) (assoc :displaced-index-offset homes))
                               (return-from make-array-call
                                 (library-call "%DISPLACED"
                                   (list length
                                         (or (cdr (assoc :element-type homes))
                                             (constant (ecase mode
                                                         (:fill t) (:octets '(unsigned-byte 8)) (:u16s '(unsigned-byte 16))
                                                         (:i16s '(signed-byte 16))
                                                         (:doubles (standard-name s "DOUBLE-FLOAT"))
                                                         (:bits (standard-name s "BIT"))
                                                         (:string (standard-name s "CHARACTER")))))
                                         (or (cdr (assoc :displaced-to homes)) (constant nil))
                                         (or (cdr (assoc :displaced-index-offset homes)) (constant 0))
                                         (or fill (constant nil)) (or adjustable (constant nil))
                                         initial (constant (if (assoc :initial-element homes) t nil))
                                         (or contents (constant nil)) (constant (if contents t nil))))))
                              ((eq mode :dynamic)
                                (library-call "%TYPED-STORAGE"
                                  (list length (cdr (assoc :element-type homes)) initial
                                        (constant (if (assoc :initial-element homes) t nil)))))
                              (t (setf vectors t) (emit :poll) (new :vector-call mode length initial)))))
                     (when contents
                       (setf storage (library-call "%INITIALIZE" (list storage contents))))
                     (if (or fill adjustable)
                         (library-call "%WRAP" (list storage (or fill (constant nil))
                                                     (or adjustable (constant nil))))
                         storage))))))
           (check-var (var &optional bindingp)
             (unless (and (symbolp var) (not (known-constant-p s var))
                          (or bindingp (not (member var lambda-list-keywords))))
               (error "Invalid fixed argument or binding ~S" var))
             var)
           (patch-number (parent key value)
             ;; Load the owner through a traced root. A second path to the
             ;; same owner sees the completed edge and skips construction.
             (let* ((owner (new :literal (literal-root s parent)))
                    (index (when (integerp key) (constant key)))
                    (old (if index (new :svref owner index) (new key owner)))
                    (done (gensym)))
               (emit :branch-nil (new :tag-test old (constant t) :null) done)
               (let ((part (constant value)))
                 (if index
                     (new :svstore owner index part)
                     (let ((writer (if (eq key :car) "%WRITE-CAR" "%WRITE-CDR")))
                       (new :symbol-cell (position (intern writer packages) cell-ops) owner part))))
               (emit :label done)))
           (constant (value)
             (cond ((null value) (new :nil))
                   ((characterp value) (new :character (char-code value)))
                   ;; Equal file strings can share a pool entry only if their
                   ;; array element types agree. Keep byte strings in the graph.
                   #+egcl
                   ((and helper-slot (world-resident (session-world s)) (typep value 'base-string))
                    (new :literal (literal-root s value)))
                   ((stringp value) (new :string (string-index s value)))
                   ((or (consp value) (simple-vector-p value) (simple-bit-vector-p value)
                        (and helper-slot (or (hash-table-p value) (packagep value)
                                             (typep value '(vector (unsigned-byte 8)))
                                             (typep value '(vector (unsigned-byte 16)))
                                             (typep value '(vector (signed-byte 16)))
                                             (numeric-literal-code value)
                                             ;; The FASL graph rebuilds these.
                                             (md-array-literal-p value)))
                        (pathname-literal (session-world s) value))
                    ;; Native expanders keep the original objects in this heap.
                    (let* ((plan (unless helper-slot (cold-literal-plan s value #'patch-number)))
                           (home (new :literal (literal-root s (or plan value)))))
                      (if plan
                          (new :call (cdr (slot-for (list (intern "%REALIZE-PATHS" packages)))) home)
                          home)))
                   ((symbolp value) (new :symbol (symbol-index s value)))
                   ((typep value 'complex)
                    ;; The resident heap and FASL metadata can hold the
                    ;; box directly. Only cold code builds it from parts.
                    (if (and helper-slot (world-resident (session-world s)))
                        (new :literal (literal-root s value))
                        (let ((real (constant (realpart value)))
                              (imag (constant (imagpart value))))
                          (emit :poll)
                          (new :make-complex real imag))))
                   ((typep value 'ratio)
                    (new :rational-divide (constant (numerator value))
                         (constant (denominator value))))
                   ((typep value 'single-float)
                    (new :bits-single (constant (binary32-bits value))))
                   ((typep value 'double-float)
                    ;; Reuse a traced box inside loops. Keep the word pair
                    ;; for cold code and for the initial accumulator of an
                    ;; unboxed reduction outside the loop.
                    (if (and (or active-counters tags) helper-slot
                             (world-resident (session-world s)))
                        (new :literal (literal-root s value))
                        (multiple-value-bind (low high) (binary64-bits value)
                          (let ((a (constant low)) (b (constant high)))
                            (emit :poll)
                            (new :words-double a b)))))
                   ((typep value '(signed-byte 63)) (new :constant value))
                   ;; Rebuild a bignum from 31-bit digits. Overflowing
                   ;; products and sums resume through the exact helper.
                   ((integerp value)
                    (new :add (new :rational-product (constant (ash value -31))
                                   (constant 2147483648))
                         (constant (ldb (byte 31 0) value))))
                   ((and helper-slot (live-literal-session-p s))
                    (new :literal (literal-root s value)))
                   (t (error "Unsupported seed literal ~S" value))))
           (check-type-spec (spec)
             (setf spec (expand-derived-type s spec env))
             ;; Keep only facts the optimizer can represent. In particular
             ;; an unbounded INTEGER need not fit in a fixnum.
             (let ((bounds (target-fixnum-interval s spec)))
               (cond ((member spec '(function fixnum)) spec)
                     ;; Core tracks callability. A declared signature alone
                     ;; cannot justify dropping argument or result checks.
                     ((and (consp spec) (eq (first spec) 'function)
                           (<= (length spec) 3)
                           (or (eq (second spec) '*) (listp (second spec))))
                      'function)
                     ((and (consp spec) (eq (first spec) 'simple-vector)
                           (= 2 (length spec)) (typep (second spec) '(unsigned-byte 30)))
                      spec)
                     (bounds (cons 'integer bounds))
                     ((type-test-form s spec nil :env env) nil)
                     ;; An array of any rank carries no fact.
                     ((array-spec-p spec) nil)
                     ;; In user code a declaration this compiler cannot
                     ;; represent, such as (OR STRUCTURE-OBJECT
                     ;; STANDARD-OBJECT) or a type a FASL defined, just
                     ;; carries no fact: implementations may ignore type
                     ;; declarations. Library builds still reject it.
                     ((world-resident (session-world s)) nil)
                     (t (error "Unsupported seed type ~S" spec)))))
           (array-spec-p (spec)
             (and (consp spec)
                  (member (car spec) (list (standard-name s "ARRAY") (standard-name s "SIMPLE-ARRAY")))
                  (<= (length spec) 3)
                  (let ((dims (if (cddr spec) (third spec) '*)))
                    (or (eq dims '*) (typep dims '(integer 0 7))
                        (and (listp dims)
                             (every (lambda (d) (or (eq d '*) (typep d '(integer 0 4294967293)))) dims))))))
           (special-names (xs)
             (remove-duplicates
              (loop for form in xs while (and (consp form) (eq 'declare (car form)))
                    append (loop for spec in (cdr form) when (eq (car spec) 'special)
                                 append (mapcar #'check-var (cdr spec))))))
           (binding-specials (body bindings)
             (let ((names (special-names body)))
               (loop for binding in bindings
                     for name = (if (consp binding) (car binding) binding)
                     when (globally-special-p s name) do (pushnew name names))
               names))
           (dynamic-vars (names vars)
             (append (loop for name in names collect (list name :special (symbol-index s name)))
                     vars))
           (assert-interval (value assertion &optional (policy (environment-policy env)))
             ;; A declaration failure is observable even in optimized code.
             ;; Use the ordinary condition path, never a speculative bailout.
             (when (plusp (second (assoc 'safety policy)))
               (destructuring-bind (spec low high) assertion
                 (let ((miss (gensym)) (done (gensym)))
                   (push miss check-labels)
                   (push done check-labels)
                   (emit :branch-nil (new :fixnum-test value (constant t) low high) miss)
                   (emit :jump done)
                   (emit :label miss)
                   (new :call (cdr (slot-for (list (condition-symbol s "%DECLARED-TYPE-ERROR"))))
                        value (constant spec))
                   ;; ERROR never resumes here. Fail closed even if the
                   ;; private helper is replaced with a returning function.
                   (emit :numeric-failure)
                   (emit :label done)))))
           (integer-assertion (spec fact)
             (when (and diagnostic
                        (or (eq fact 'fixnum) (and (consp fact) (eq (car fact) 'integer))))
               (cons spec (if (eq fact 'fixnum) (target-fixnum-interval s fact) (cdr fact)))))
           (the-assertion (spec)
             ;; THE checks only the primary value. Of a VALUES type, that is
             ;; its first type when required; after &OPTIONAL or &REST, or
             ;; with none, the primary may be absent and there is no fact.
             (when (and (consp spec) (member (car spec) (list 'values (standard-name s "VALUES"))))
               (let ((first (second spec)))
                 (setf spec (if (and (cdr spec) (not (member first lambda-list-keywords)))
                                first
                                t))))
             (let ((fact (check-type-spec spec)))
               (when (plusp (second (assoc 'safety (environment-policy env))))
                 (integer-assertion spec fact))))
           (type-declarations (body)
             (loop for decl in (declaration-specs body)
                   when (eq (car decl) 'type) collect (cdr decl)
                   else when (member (car decl) '(fixnum bit)) collect decl))
           (declare-variable (name spec var bound-p &optional (policy (environment-policy env)))
             (let ((fact (check-type-spec spec)))
               ;; A free declaration may name a variable with no local
               ;; binding. Validate its syntax without inventing a home.
               (unless var (check-var name))
               ;; A free declaration must not change the enclosing home's facts.
               (when (and bound-p var (integerp (cdr var)))
                 (when (and (consp spec)
                            (eq (car spec) (standard-name s "SIMPLE-ARRAY"))
                            (eq (second spec) (standard-name s "DOUBLE-FLOAT")))
                   (push (cdr var) double-arrays))
                 (when fact (push (cons (cdr var) fact) types)))
               (let ((check (and var (integer-assertion spec fact))))
                 (when check
                   (let ((prior (assoc name (environment-integer-assertions env))))
                     (push (list* name check (cdr prior)) (environment-integer-assertions env))
                     (assert-interval (expr name (list var)) check policy))))))
           (declarations (body vars &optional bound)
             (dolist (decl (type-declarations body))
               (dolist (name (cdr decl))
                 (unless (assoc name bound)
                   (declare-variable name (car decl) (assoc name vars) nil))))
             (loop while (and (consp (car body)) (eq 'declare (caar body))) do (pop body))
             body)
           (for-effect (source vars)
             ;; No primary value flows out of a discarded IF. Still expand
             ;; and evaluate its test once, and preserve control transfers.
             (let ((x (expand-source source env)))
               (cond ((and (consp x) (eq (car x) 'if))
                      (destructuring-bind (op test yes &optional no) x
                        (declare (ignore op))
                        (let ((else (gensym)) (done (and no (gensym))))
                          (branch-if-false test vars else)
                          (for-effect yes vars)
                          (when done (emit :jump done))
                          (emit :label else)
                          (when done
                            (for-effect no vars)
                            (emit :label done)))))
                     (x (expanded-expr x vars)))))
           (forms (xs vars)
             (loop while (cdr xs) do (for-effect (pop xs) vars))
             (if xs (expr (car xs) vars) (constant nil)))
           (in-scope (inner thunk)
             (let ((outer env))
               (unwind-protect (progn (setf env inner) (funcall thunk))
                 (setf env outer))))
           (in-context (xs vars context)
             (ecase context
               ((nil) (forms xs vars))
               (:save (save-forms xs vars))
               (:return (finish-forms xs vars))))
           (scoped-p (op)
             (or (scope-operator-p s op) (eq op (standard-name s "EVAL-WHEN"))))
           (scoped (form vars context)
             (if (eq (car form) (standard-name s "EVAL-WHEN"))
                 (in-context (when (or (member :execute (second form))
                                       (member (standard-name s "EVAL") (second form)))
                               (cddr form)) vars context)
                 (multiple-value-bind (inner body) (scope-body env form)
                   (let ((scope (dynamic-vars (special-names body) vars)))
                     (in-scope inner (lambda ()
                                       (in-context (declarations body vars) scope context)))))))
           (binding (form vars &optional save)
             (in-scope env (lambda () (binding-body form vars save))))
           (bind-fresh-results (homes)
             ;; OPS is still reversed. Only consume a literal SAVE-VALUES
             ;; at the very end, never across a label, cleanup or call.
             ;; INPUTS already evaluated even the unused arguments. New
             ;; homes cannot alias the sources, so copies can run in order.
             (if (eq (second (car ops)) :save-values)
                 (let ((sources (cddr (pop ops))))
                   (dolist (home homes)
                     (if sources (emit :copy home (pop sources)) (emit :nil home))))
                 (apply #'emit :bind-values homes)))
           (assigned-arms (names producer)
             ;; When an arm of PRODUCER ends in VALUES, return a form that
             ;; assigns NAMES in every arm. Such values never need a packet.
             ;; Inner forms are not expanded, since a LET can shadow names.
             (let ((values (standard-name s "VALUES")) (split nil) (found nil))
               (labels ((assign (temporaries)
                          (cons 'setq (mapcan #'list names temporaries)))
                        (walk (form)
                          (cond ((and (consp form) (member (car form) '(let let*)) (= (length form) 3)
                                      (not (and (consp (third form)) (eq (car (third form)) 'declare))))
                                 (list (first form) (second form) (walk (third form))))
                                ((and (consp form) (eq (car form) 'if) (<= 3 (length form) 4))
                                 (setf split t)
                                 (list 'if (second form) (walk (third form)) (walk (fourth form))))
                                ((and (consp form) (eq (car form) values))
                                 (setf found t)
                                 ;; Evaluate every argument, bound or not.
                                 (let ((all (loop for nil in (cdr form) collect (gensym))))
                                   (list 'let (mapcar #'list all (cdr form))
                                         (assign (loop for nil in names for rest = all then (cdr rest)
                                                       collect (car rest))))))
                                (t (let ((all (loop for nil in names collect (gensym))))
                                     (list (standard-name s "MULTIPLE-VALUE-BIND") all form (assign all)))))))
                 (unless (or (member values (environment-shadowed env))
                             (member values (environment-notinline env)))
                   (let ((form (walk producer))) (and split found form))))))
           (value-binding (form vars context)
             (destructuring-bind (names producer &rest body) (cdr form)
               (mapc #'check-var names)
               (unless (= (length names) (length (remove-duplicates names)))
                 (error "Duplicate MULTIPLE-VALUE-BIND variable"))
               (let* ((fresh (loop for nil in names collect (gensym)))
                      (arms (and names (assigned-arms fresh (expand-source producer env)))))
                 (when arms
                   (let* ((start (1+ id)) (homes (loop for nil in fresh collect (new :nil)))
                          (inner (append (mapcar #'cons fresh homes) vars)))
                     (for-effect arms inner)
                     (record-span producer vars start homes)
                     (return-from value-binding
                       (in-context `((let ,(mapcar #'list names fresh) ,@body)) inner context)))))
               ;; The producer sees the outer environment. Consume its packet
               ;; before installing even the first special binding.
               (let* ((start (1+ id))
                      (homes (progn
                               (save-expanded (expand-source producer env) vars)
                               (loop repeat (length names) collect (prog1 next (incf next)))))
                      (cleanup (and (eq context :return) (binding-specials body names))))
                 (bind-fresh-results homes)
                 (when names (record-span producer vars start homes))
                 (prog1 (in-scope env (lambda ()
                                        (binding-body (list* 'let names body) vars
                                                      (if cleanup :save context) homes)))
                   (when cleanup (emit :return-saved))))))
           (implicit-block (block-name context thunk)
             ;; DEFUN and direct loops need a landing pad only when
             ;; RETURN-FROM requests the token. Keep the ordinary tail
             ;; path and primary result untouched in the common case.
             (let ((token nil) (before ops) (result nil))
               (push (cons block-name (lambda () (or token (setf token (prog1 next (incf next))))))
                     blocks)
               (setf result (funcall thunk))
               (pop blocks)
               (if (null token) result
                 (let ((body (nreverse (ldiff ops before)))
                       (landing (gensym)) (normal (gensym)))
                   (setf ops before)
                   (setf targets t)
                   (emit :push-block token landing)
                   (dolist (op body)
                     (case (second op)
                       (:return
                        (setf (second op) :save-values)
                        (push op ops)
                        (emit :jump normal))
                       (:return-saved (emit :jump normal))
                       (otherwise (push op ops))))
                   (unless context (emit :save-values result))
                   (emit :label normal)
                   (emit :pop-target)
                   (emit :label landing)
                   (case context
                     (:return (emit :return-saved))
                     ((nil) (new :bind-values)))))))
           (named-body (xs scope context)
             (implicit-block (or local-name (if (consp name) (second name) name))
                             context (lambda () (in-context xs scope context))))
           (free-variable-p (symbol)
             ;; Resident code can run before a later DEFVAR, or never run
             ;; at all. Resolve the value at execution without proclaiming
             ;; the name special in subsequent lexical bindings.
             (and helper-slot (world-resident (session-world s))
                  (symbolp symbol) (not (known-constant-p s symbol))))
           (special-read (index)
             (if helper-slot
                 (new :call (funcall helper-slot :read) (new :symbol index))
                 (new :read-special index)))
           (binding-body (form vars save &optional homes named false-target)
             (destructuring-bind (op bindings &rest body) form
               (let* ((extended vars) (raw nil) (bound 0) (specials (binding-specials body bindings))
                      (packet (and helper-slot (not (eq egcl.abi::*machine-target* :x64))))
                      (decls (type-declarations body))
                      ;; Bound declarations apply before the next LET* initializer.
                      ;; Only the check itself uses the body's optimization policy.
                      (policy (when decls
                                (environment-policy
                                 (apply-declarations env
                                   (loop for d in (declaration-specs body)
                                         when (eq (car d) 'optimize) collect d))))))
                 (flet ((install (pair)
                          (setf env (bind-variable env (car pair)
                                                  (if (member (car pair) specials)
                                                      :special :lexical)))
                          (if (member (car pair) specials)
                              (progn
                                (let ((index (symbol-index s (car pair))))
                                  (cond (packet
                                         (emit :bind-progv
                                               (new :call (funcall helper-slot :bind)
                                                    (new :symbol index) (cdr pair))))
                                        (helper-slot
                                         (emit :bind-symbol (new :symbol index) (cdr pair)))
                                        (t (emit :bind-special (cdr pair) index))))
                                (incf bound)
                                (setf extended (dynamic-vars (list (car pair)) extended)))
                              (progn
                                (when lift (push (list nil :bind-cell (cdr pair)) ops))
                                (push pair extended)))
                          (dolist (decl decls)
                            (when (member (car pair) (cdr decl))
                              (declare-variable (car pair) (car decl) pair t policy)))))
                   (let ((batch (and helper-slot (not packet) (eq op 'let*) (not homes)
                                     (cdr bindings)))
                         (remaining nil) (done nil))
                     (loop for tail on bindings for binding = (car tail) do
                       ;; Keep the original initializers as a fallback. Both
                       ;; paths install identical individual unwind records.
                       (when (and batch (not remaining) (consp binding)
                                  (eq (car binding) (second binding)))
                         (let ((run (current-binding-run s env extended tail decls)))
                           (when (cdr run)
                             (let ((slow (gensym)))
                               (setf remaining run done (gensym))
                               (emit :branch-nil
                                     (apply #'new :bind-current
                                            (loop for sym in run collect (new :symbol (symbol-index s sym))))
                                     slow)
                               (emit :jump done)
                               (emit :label slow)))))
                       (destructuring-bind (name &optional init)
                           (if (symbolp binding) (list binding) binding)
                         ;; FLET binds a fresh function home. LABELS instead
                         ;; initializes its recursive cells with SETQ.
                         (let* ((var (check-var name t))
                                (home (cond (homes
                                             (let ((source (pop homes)))
                                               (if (functionp source) (funcall source extended) source)))
                                            ((and helper-slot (consp init) (eq (car init) *local-lambda*))
                                             (lift-lambda (cddr init) extended (third init) t (second init)))
                                            (t (new :copy (expr init extended)))))
                                (pair (cons var home)))
                           (push pair raw)
                           (when (eq op 'let*) (install pair))))
                       (when remaining
                         (pop remaining)
                         (unless remaining (emit :label done)))))
                   ;; LET evaluates every initializer in the outer environment.
                   (when (eq op 'let) (mapc #'install (reverse raw))))
                 (setf env (apply-declarations env (declaration-specs body)))
                 (let ((begin (1+ id))
                       (xs (declarations body extended raw))
                       (scope (dynamic-vars specials extended)))
                   (when (and debug-scope (assoc debug-scope scope))
                     (setf xs (debug-scope-body debug-scope scope raw specials xs)))
                   (if (and false-target (zerop bound) xs)
                       ;; A lexical body in test position can branch out
                       ;; directly, including through numeric predicates.
                       (progn
                         (loop while (cdr xs) do (for-effect (pop xs) scope))
                         (branch-if-false (car xs) scope false-target))
                       (let ((value (if named (named-body xs scope save) (in-context xs scope save))))
                         ;; The initializer has completed at BEGIN. Only expose
                         ;; direct lexical homes, never a dynamic binding.
                         (when (and *record-debug-locals* (not named) (<= begin id))
                           (loop for (var . home) in raw
                                 when (and (integerp home) (>= home arity)
                                           (not (member var specials)) (symbol-package var))
                                   do (push (vector (symbol-name var) home begin (1+ id)) debug-locals)))
                         (loop repeat bound do (emit (if packet :end-progv :unbind-special)))
                         (if false-target (emit :branch-nil value false-target) value)))))))
           (simple-fixnum-p (x vars)
             (or (typep x '(signed-byte 63))
                 (let ((home (and (symbolp x) (cdr (assoc x vars)))))
                   (and (integerp home)
                        (let ((type (cdr (assoc home types))))
                          (or (eq type 'fixnum)
                              (and (consp type) (eq (first type) 'integer))))))))
           (binary-order-p (x)
             (and (consp x) (member (car x) '(< > <= >=))
                  (consp (cdr x)) (consp (cddr x)) (null (cdddr x))
                  (not (member (car x) (environment-shadowed env)))
                  (not (member (car x) (environment-notinline env)))))
           (order-branch (x vars else)
             ;; Compare only after both operands have run in source order.
             ;; Swapping the resulting homes implements > and <=. For a
             ;; non-strict predicate the GE edge is the successful one.
             (let* ((op (car x))
                    (reversep (member op '(> <=)))
                    (yes (when (member op '(<= >=)) (gensym)))
                    (target (or yes else))
                    (typed (and (simple-fixnum-p (second x) vars)
                                (simple-fixnum-p (third x) vars))))
               (flet ((compare (a b)
                        (let ((left (if reversep b a)) (right (if reversep a b)))
                          (if typed (emit :exit-ge left right target)
                              (compare-branch left right target)))))
                 (if (or typed (typep (third x) '(signed-byte 63)))
                     (compare (expr (second x) vars) (expr (third x) vars))
                     (destructuring-bind (a b) (inputs (cdr x) vars)
                       (compare a b))))
               (when yes
                 (emit :jump else)
                 (emit :label yes))))
           (inline-eq-p (name)
             (and (eq name 'eq)
                  (not (member name (environment-shadowed env)))
                  (not (member name (environment-notinline env)))))
           (branch-eq-true (x vars yes)
             (destructuring-bind (left right) (cdr x)
               ;; Reading a lexical variable or an immediate literal
               ;; cannot change the left operand. Save it before a
               ;; potentially effectful RHS, including a lexical SETQ.
               (let* ((value (expr left vars))
                      (rhs (expand-source right env))
                      (literal (if (and (consp rhs) (eq (car rhs) 'quote)) (second rhs) rhs))
                      (a (if (or (and (symbolp rhs) (integerp (cdr (assoc rhs vars))))
                                 (characterp literal) (typep literal '(signed-byte 63)))
                             value (new :copy value)))
                      (b (expanded-expr rhs vars)))
                 (emit :branch-eq a b yes))))
           (branch-if-false (test vars else &optional success)
             ;; For (IF test T next), branch directly to the shared
             ;; success label when EQ can fall through on a mismatch.
             ;; Expand TEST only once, including on the generic path.
             (let ((x (expand-source test env :compiler-macros :predicate)))
               (cond ((and success (consp x) (inline-eq-p (car x)))
                      (with-source x (lambda () (branch-eq-true x vars success))))
                     (success
                      (let ((next (gensym)))
                        (branch-expanded x vars next)
                        (emit :jump success)
                        (emit :label next)))
                     (t (branch-expanded x vars else)))))
           (branch-expanded (x vars else)
               (with-source x (lambda () (cond
                 ((and (consp x) (member (car x) '(let let*)))
                  (in-scope env (lambda () (binding-body x vars nil nil nil else))))
                 ;; Negating a condition swaps the two edges. Preserve
                 ;; primary-value evaluation and expand the operand once.
                 ((and (consp x) (consp (cdr x)) (null (cddr x))
                       (or (eq (car x) 'not) (eq (car x) (standard-name s "NULL")))
                       (not (member (car x) (environment-shadowed env)))
                       (not (member (car x) (environment-notinline env))))
                  (let ((yes (gensym)))
                    (branch-if-false (second x) vars yes)
                    (emit :jump else)
                    (emit :label yes)))
                 ;; Nested IF consumes only the primary truth value.
                 ;; AND can share its failure edge and OR its success
                 ;; edge. Neither needs a materialized result at a join.
                 ((and (consp x) (eq (car x) 'if))
                  (destructuring-bind (op predicate yes &optional no) x
                    (declare (ignore op))
                    (cond ((and (null yes) (eq no t))
                           (branch-if-false predicate vars nil else))
                          ((null no)
                           (branch-if-false predicate vars else)
                           (branch-if-false yes vars else))
                          ((eq yes t)
                           (let ((done (gensym)))
                             (branch-if-false predicate vars nil done)
                             (branch-if-false no vars else)
                             (emit :label done)))
                          (t
                           (let ((alternative (gensym)) (done (gensym)))
                             (branch-if-false predicate vars alternative)
                             (branch-if-false yes vars else)
                             (emit :jump done)
                             (emit :label alternative)
                             (branch-if-false no vars else)
                             (emit :label done))))))
                 ;; A sign predicate in branch position needs only the
                 ;; checked real comparison. Evaluate its argument once.
                 ((and (consp x) (consp (cdr x)) (null (cddr x))
                       (or (eq (car x) (standard-name s "PLUSP"))
                           (eq (car x) (standard-name s "MINUSP")))
                       (not (member (car x) (environment-shadowed env)))
                       (not (member (car x) (environment-notinline env)))
                       (world-number-package (session-world s)))
                  (let ((value (expr (second x) vars)) (zero (constant 0)))
                    (if (eq (car x) (standard-name s "PLUSP"))
                        (compare-branch zero value else)
                        (compare-branch value zero else))))
                 ;; Only tagged fixnums can use word equality here.
                 ;; Save the operand once for the ordinary ZEROP call
                 ;; on floats, bignums, ratios, complex values and errors.
                 ((and (consp x) (eq (car x) (standard-name s "ZEROP"))
                       (consp (cdr x)) (null (cddr x))
                       (not (member (car x) (environment-shadowed env)))
                       (not (member (car x) (environment-notinline env)))
                       (world-number-package (session-world s)))
                  (let ((value (expr (second x) vars))
                        (yes (gensym)) (slow (gensym)))
                    (destructuring-bind (low high) (target-fixnum-interval s 'fixnum)
                      ;; On a hit the value itself is true, including zero.
                      (emit :branch-nil (new :fixnum-test value value low high) slow))
                    (emit :branch-eq value (constant 0) yes)
                    (emit :jump else)
                    (emit :label slow)
                    (emit :branch-nil (new :call (cdr (slot-for x)) value) else)
                    (emit :label yes)))
                 ;; Branch on the words directly. Materializing T or NIL
                 ;; for every CASE key consumes two extra frame homes.
                 ((and (consp x) (inline-eq-p (car x)))
                  (let ((yes (gensym)))
                    (branch-eq-true x vars yes)
                    (emit :jump else)
                    (emit :label yes)))
                 ((binary-order-p x) (order-branch x vars else))
                 (t (emit :branch-nil (expanded-expr x vars) else))))))
           (conditional (form vars)
             (destructuring-bind (op test yes &optional no) form
               (declare (ignore op))
               (let ((else (gensym)) (done (gensym)) (dst next))
                 (incf next)
                 (branch-if-false test vars else)
                 (emit :copy dst (expr yes vars))
                 (emit :jump done)
                 (emit :label else)
                 (emit :copy dst (expr no vars))
                 (emit :label done)
                 dst)))
           (counted (var count result body vars context &optional real-limit)
             (check-var var)
             (let* ((limit (new :copy (expr count vars)))
                    (i (constant 0))
                    (bindings (acons var i vars))
                    (scope (apply-declarations (bind-variable env var :lexical)
                                               (declaration-specs body)))
                    (head (gensym)) (end (gensym)))
               (when lift (push (list nil :bind-cell i) ops))
               (emit :label head)
               (emit :poll)
               ;; DOTIMES binds the index once more for the result form.
               (in-scope scope
                 (lambda ()
                   (dolist (decl (type-declarations body))
                     (when (member var (cdr decl))
                       (declare-variable var (car decl) (car bindings) t)))))
               ;; DOTIMES requires an integer. LOOP BELOW accepts real
               ;; bounds and must compare them without truncating.
               (if real-limit
                   (compare-branch (lexical-value i) limit end)
                   (emit :exit-ge (lexical-value i) limit end))
               ;; The induction home counts completed iterations exactly
               ;; unless the body writes it, including from a nested loop.
               (let ((counter (cons i id)))
                 (push counter active-counters)
                 (in-scope scope
                   (lambda ()
                     (tagbody-effects (declarations body bindings (list (car bindings)))
                                      bindings)))
                 (pop active-counters)
                 (when (and (cdr counter) (not (assoc i cells)))
                   (push (cdr counter) trip-tests)))
               (emit :add i (lexical-value i) (constant 1))
               (when lift (push (list nil :update-cell i) ops))
               (emit :jump head)
               (emit :label end)
               (in-scope scope (lambda () (in-context (list result) bindings context)))))
           (counted-p (op)
             ;; Minimal seed sessions lower WHILE and counted LOOP directly,
             ;; before the library macro environment has been installed.
             (or (eq op (standard-name s "DOTIMES")) (eq op *primitive-loop*)
                 (eq op (standard-name s "LOOP"))))
           (counted-form (x vars context)
             (implicit-block nil context
               (lambda ()
                 (if (eq (car x) (standard-name s "DOTIMES"))
                     (destructuring-bind ((i n &optional result) &rest body) (cdr x)
                       ;; Use the ordinary LET machinery for dynamic bindings.
                       ;; The count stays outside the declaration scope and
                       ;; the private counter also supplies the final binding.
                       (if (binding-specials body (list i))
                           (let ((index (gensym)) (decls nil))
                             (loop while (and (consp (car body)) (eq (caar body) 'declare))
                                   do (push (pop body) decls))
                             (setf decls (nreverse decls))
                             (counted index n
                                      `(let ((,i ,index)) ,@decls ,result)
                                      (list `(let ((,i ,index)) ,@decls
                                               (,(standard-name s "TAGBODY") ,@body)))
                                      vars context))
                           (counted i n result body vars context)))
                     (loop-form x vars context)))))
           (loop-form (x vars context)
             ;; LOOP WHILE test DO form, with a mapped poll at each header.
             (when (and (= (length x) 5) (symbolp (second x)) (symbolp (fourth x))
                        (string= (second x) "WHILE") (string= (fourth x) "DO"))
               (let ((head (gensym)) (end (gensym)))
                 (emit :label head)
                 (emit :poll)
                 (branch-if-false (third x) vars end)
                 (expr (fifth x) vars)
                 (emit :jump head)
                 (emit :label end)
                 (return-from loop-form (in-context '(nil) vars context))))
             ;; Counted LOOP subset. Clause names are package-independent.
             (destructuring-bind (op for i below count do action finally return) x
               (declare (ignore op))
               (unless (and (equal (mapcar #'symbol-name (list for below do finally))
                                   '("FOR" "BELOW" "DO" "FINALLY"))
                            (consp return) (eq (car return) (standard-name s "RETURN"))
                            (= (length return) 2))
                 (error "Unsupported LOOP syntax ~S" x))
               (counted i count (second return) (list action) vars context
                        (not (or (integerp count) (simple-fixnum-p count vars))))))
           (record-span (source vars start homes)
             ;; Enclosing expressions finish last and come first.
             (when (and *reuse-loop-values* (consp source) (<= start id))
               (multiple-value-bind (cost simple) (pure-value-cost s source vars env)
                 (when cost
                   (push (list* start id cost homes
                                (loop for x in simple collect (resolve (cdr (assoc x vars)))))
                         spans)))))
           (expr (source vars)
             (let* ((start (1+ id)) (home (expanded-expr (expand-source source env) vars)))
               (record-span source vars start (list home))
               home))
           (standard-function-form-p (source)
             (and (consp source) (symbolp (car source))
                  (eq (symbol-package (car source)) (world-cl-package (session-world s)))
                  (not (gethash (car source) (session-macros s)))
                  ;; Intrinsic macros also take unevaluated syntax. Retrying
                  ;; e.g. a malformed DEFCLASS as FUNCALL evaluates its name.
                  (not (intrinsic-macro-p (car source) (world-cl-package (session-world s))))
                  (not (member (symbol-name (car source))
                               '("BLOCK" "CATCH" "EVAL-WHEN" "FLET" "FUNCTION" "GO" "IF" "LABELS"
                                 "LET" "LET*" "LOAD-TIME-VALUE" "LOCALLY" "MACROLET"
                                 "MULTIPLE-VALUE-CALL" "MULTIPLE-VALUE-PROG1" "PROGN" "PROGV"
                                 "QUOTE" "RETURN-FROM" "SETQ" "SYMBOL-MACROLET" "TAGBODY" "THE"
                                 "THROW" "UNWIND-PROTECT")
                               :test #'equal))))
           (md-array-library ()
             ;; Only user code: the libraries and the compiler use
             ;; rank-one arrays, and their images stay unchanged.
             ;; Callable adapters for CL functions keep the native operation.
             (let* ((w (session-world s)) (pkg (world-current w))
                    (home (and pkg (gethash pkg (world-names w))))
                    (base (if (consp name) (second name) name)))
               (and home (eq pkg (gethash home (world-packages w)))
                    (not (equal home "EGCL.XC"))
                    (not (and (symbolp base) (eq (symbol-package base) (world-cl-package w))))
                    (world-vector-package w))))
           (md-dimensions-p (dims)
             ;; True unless DIMS is known to be an integer or a singleton
             ;; list, or is the checked temporary of MD-MAKE-ARRAY-FORM.
             (cond ((integerp dims) nil)
                   ((and (consp dims) (eq (car dims) 'quote))
                    (let ((value (second dims)))
                      (not (or (integerp value) (and (consp value) (null (cdr value)))))))
                   ((and (symbolp dims) (get dims 'md-checked)) nil)
                   (t t)))
           (md-make-array-form (x)
             (destructuring-bind (op dims &rest options) x
               (if (and (consp dims) (eq (car dims) 'quote))
                   (list* (intern "%MAKE-MD-ARRAY" (md-array-library)) dims options)
                   (let ((temp (make-symbol "DIMENSIONS")))
                     (setf (get temp 'md-checked) t)
                     `(,(standard-name s "LET") ((,temp ,dims))
                       (if (and (,(standard-name s "LISTP") ,temp)
                                (not (and ,temp (,(standard-name s "NULL") (cdr ,temp)))))
                           (,(intern "%MAKE-MD-ARRAY" (md-array-library)) ,temp ,@options)
                           (,op ,temp ,@options)))))))
           (predicate-kind (x)
             (let ((name (call-name s x)))
               (unless (member name (environment-shadowed env))
                 (if (eq name 'not) :null (tag-kind s name #'second)))))
           (expanded-expr (x vars)
             (with-source x (lambda () (expanded-expr-0 x vars))))
           (expanded-expr-0 (x vars)
             (if (and diagnostic (consp x) (world-resident (session-world s))
                      (standard-function-form-p x))
                 ;; A standard function called with arguments the compiler
                 ;; cannot destructure, such as (CAR X Y), signals
                 ;; PROGRAM-ERROR when called, not when compiled (#798):
                 ;; compile a call through the symbol, whose entry check
                 ;; signals. Only when nothing was emitted for the form.
                 (let ((before ops))
                   (handler-case (expanded-expr-1 x vars)
                     (program-error (condition)
                       (if (eq ops before)
                           (computed-call (list* (standard-name s "FUNCALL")
                                                 (list (standard-name s "QUOTE") (car x))
                                                 (cdr x))
                                          vars nil)
                           (error condition)))))
                 (expanded-expr-1 x vars)))
           (expanded-expr-1 (x vars)
             (cond
               ((and (consp x) (world-resident (session-world s))
                     (or (eq (car x) (standard-name s "DEFCONSTANT"))
                         (eq (car x) (standard-name s "DEFPARAMETER"))))
                (destructuring-bind (op name init &optional doc) x
                  (unless (and name (symbolp name)
                               (not (member (symbol-home (session-world s) name)
                                            '("COMMON-LISP" "KEYWORD") :test #'equal))
                               (or (null doc) (stringp doc)))
                    (error 'program-error))
                  (expr `(,(intern (if (eq op (standard-name s "DEFCONSTANT"))
                                       "ADD-NESTED-CONSTANT" "ADD-NESTED-PARAMETER")
                                   (lookup-package (session-world s) "EGCL.XC"))
                          ',name ,init ,doc) vars)))
               ((and (consp x) (world-mop-package (session-world s))
                     (eq (car x) (standard-name s "DEFMETHOD")))
                (expr (nested-method-form s x) vars))
               ;; DEFVAR below top level: evaluate the value here, with its
               ;; lexical environment, only when the variable is unbound.
               ((and (consp x) (world-resident (session-world s))
                     (eq (car x) (standard-name s "DEFVAR")))
                (destructuring-bind (op name &optional (init nil initp) doc) x
                  (declare (ignore op))
                  (unless (and name (symbolp name) (or (null doc) (stringp doc)))
                    (error 'program-error))
                  (let ((xc (lookup-package (session-world s) "EGCL.XC")))
                    (expr (if initp
                              `(if (boundp ',name)
                                   (,(intern "ADD-NESTED-VARIABLE" xc) ',name ,doc)
                                   (,(intern "ADD-NESTED-PARAMETER" xc) ',name ,init ,doc))
                              `(,(intern "ADD-NESTED-VARIABLE" xc) ',name ,doc))
                          vars))))
               ((and (consp x) (world-resident (session-world s))
                     (eq (car x) (standard-name s "DEFSTRUCT")))
                (expr (nested-structure-form s x) vars))
               ((and (consp x) (world-resident (session-world s))
                     (world-mop-package (session-world s))
                     (eq (car x) (standard-name s "DEFCLASS")))
                (expr (nested-class-form s x) vars))
               ((and (consp x) (world-resident (session-world s))
                     (eq (car x) (standard-name s "DEFTYPE")))
                (expr (runtime-type-form s x t) vars))
               ((and (consp x) (world-resident (session-world s))
                     (or (eq (car x) (standard-name s "DEFINE-SETF-EXPANDER"))
                         (and (eq (car x) (standard-name s "DEFSETF"))
                              (listp (third x)))))
                (expr (nested-place-form s x) vars))
               ;; Other defining forms below top level run through EVAL,
               ;; which processes them as top-level forms. Their bodies
               ;; see the global environment, not enclosing lexicals.
               ((and (consp x) (world-resident (session-world s))
                     (member (car x) (definition-operators s))
                     (not (eq (car x) (standard-name s "DEFMETHOD"))))
                (expr `(,(standard-name s "EVAL") ',x) vars))
               ;; Arrays of rank other than one live in the vector library.
               ((and (consp x) (eq (car x) (standard-name s "AREF"))
                     (not (eql (length (cdr x)) 2)) (md-array-library))
                (expr (cons (intern (if (eql (length (cdr x)) 3) "%MD-AREF2" "%MD-AREF")
                                    (md-array-library))
                            (cdr x))
                      vars))
               ((and (consp x) (eq (car x) (standard-name s "MAKE-ARRAY")) (cdr x)
                     (md-array-library) (md-dimensions-p (second x)))
                (expr (md-make-array-form x) vars))
               ;; OPEN sees no DEFTYPE at run time. Expand a quoted
               ;; element type here, as MAKE-ARRAY does.
               ((and (consp x) (eq (car x) (standard-name s "OPEN"))
                     (loop for (key value) on (cddr x) by #'cddr
                           thereis (and (eq key :element-type) (consp value)
                                        (eq (car value) 'quote) (consp (cdr value))
                                        (not (eq (second value)
                                                 (expand-derived-type s (second value) env))))))
                (expr (list* (car x) (second x)
                             (loop for (key value) on (cddr x) by #'cddr
                                   append (list key
                                                (if (and (eq key :element-type) (consp value)
                                                         (eq (car value) 'quote))
                                                    (list 'quote (expand-derived-type
                                                                  s (second value) env))
                                                    value))))
                      vars))
               ((and local-links (assoc x local-links))
                (new :function (funcall (cdr (assoc x local-links)))))
               ((assoc x vars)
                (let ((place (cdr (assoc x vars))))
                  (cond ((consp place) (special-read (second place)))
                        ((functionp place) (new :car (resolve place)))
                        (t (lexical-value place)))))
               ((and (symbolp x) (globally-special-p s x)) (special-read (symbol-index s x)))
               ((or (eq x t) (keywordp x) (stringp x) (simple-vector-p x)
                    (and helper-slot (or (typep x '(vector (unsigned-byte 8))) (typep x '(vector (unsigned-byte 16)))
                                         (typep x '(vector (signed-byte 16))) (numeric-literal-code x) (packagep x)))
                    (simple-bit-vector-p x) (characterp x)) (constant x))
               ((and (symbolp x) (nth-value 1 (gethash x (session-constants s))))
                (let ((value (gethash x (session-constants s))))
                  ;; Compile-time helpers share the private session object.
                  ;; Only file code must wait for its load-time binding.
                  (cond ((not (instance-constant-p value)) (constant value))
                        (file-body (special-read (symbol-index s x)))
                        (t (new :literal (literal-root s value))))))
               ((or (integerp x) (null x) (typep x 'ratio) (typep x 'complex)
                    (typep x 'single-float) (typep x 'double-float))
                (constant x))
               ((and (atom x) (pathname-literal (session-world s) x)) (constant x))
               ((md-array-literal-p x) (constant x))
               ((free-variable-p x)
                (note-undefined-variable s x)
                (special-read (symbol-index s x)))
               ((and (atom x) (not (symbolp x)) helper-slot (live-literal-session-p s))
                (constant x))
               ((atom x) (error "Unknown seed expression ~S" x))
               ((eq (car x) *local-lambda*) (lift-lambda (cddr x) vars (third x) nil (second x)))
               ((eq (car x) 'lambda) (lift-lambda x vars))
               ((and (eq (car x) 'function) (consp (second x)) (eq (car (second x)) 'lambda))
                (unless (= 2 (length x)) (error "Invalid FUNCTION form"))
                (lift-lambda (second x) vars))
               ((eq (car x) 'function)
                (destructuring-bind (name) (cdr x)
                  ;; Capture the current function, not a call-site forwarder.
                  (when (and helper-slot (world-resident (session-world s))
                             (or (source-function-name-p s name)
                                 (and (consp name) (eq (car name) (standard-name s "SETF")))
                                 (eq name (standard-name s "INITIALIZE-INSTANCE"))
                                 (eq name (standard-name s "SLOT-UNBOUND"))
                                 (eq name (standard-name s "NO-APPLICABLE-METHOD"))
                                 (eq name (standard-name s "PRINT-OBJECT"))))
                    (let ((slot (cdr (slot-for (list (standard-name s "FDEFINITION")))))
                          (symbol (constant name)))
                      (return-from expanded-expr-1
                        (if (and name (symbolp name) (source-function-name-p s name)
                                 (eq egcl.abi::*machine-target* :x64))
                            ;; The same resolver cache as FUNCALL certifies
                            ;; helper overrides or an ordinary live linkage
                            ;; cell. Leave every miss to FDEFINITION.
                            (let ((miss (gensym)) (done (gensym))
                                  (result (new :function (funcall helper-slot :resolve))))
                              (emit :symbol-cell result 14 symbol result)
                              (emit :branch-nil result miss)
                              (emit :jump done)
                              (emit :label miss)
                              (emit :call result slot symbol)
                              (emit :label done)
                              result)
                            (new :call slot symbol)))))
                  (let ((slot (or (slot-for (list name))
                                  (and primitive-slot (funcall primitive-slot name)))))
                    (cond (slot (new :function (cdr slot)))
                          ;; FUNCALL and NOT compile inline and have no slot,
                          ;; but the running image has their functions.
                          ((and helper-slot (world-resident (session-world s)))
                           (new :call (cdr (slot-for (list (standard-name s "FDEFINITION"))))
                                (constant name)))
                          (t (error "Unknown function object ~S" name))))))
               ((inline-eq-p (call-name s x))
                (destructuring-bind (left right)
                    (inputs (if (eq (car x) 'eq) (cdr x) (cddr x)) vars)
                  (let ((yes (gensym)) (done (gensym)) (result (constant nil)))
                    (emit :branch-eq left right yes)
                    (emit :jump done)
                    (emit :label yes)
                    (emit :copy result (constant t))
                    (emit :label done)
                    result)))
               ((and alist-op (eq (car x) alist-op))
                (unless (and (= (length x) 4) (member (second x) '(:try-assoc :try-rassoc :exclude-char)))
                  (error "Invalid alist probe"))
                (let ((args (inputs (cddr x) vars)))
                  (if (member egcl.abi::*machine-target* '(:x64 :aarch64))
                      (apply #'new :vector-call (second x) args)
                      (constant nil))))
               ((and slice-op (eq (car x) slice-op))
                (unless (and (= (length x) 5) (member (second x) '(:slice :uppercase :lowercase)))
                  (error "Invalid string slice"))
                (let ((args (inputs (cddr x) vars)))
                  (if (member egcl.abi::*machine-target* '(:x64 :aarch64))
                      (progn (emit :poll) (apply #'new :vector-call (second x) args))
                      (constant nil))))
               ((and buffer-op (eq (car x) buffer-op))
                (let* ((kind (second x)) (out (member kind '(:buffer-write :buffer-open)))
                       (args (inputs (cddr x) vars)))
                  (unless (and (member kind '(:buffer-read :buffer-write :buffer-peek :buffer-nonspace :buffer-open))
                               (= (length args) (case kind (:buffer-open 0) (:buffer-write 2) (t 1))))
                    (error "Invalid stream probe"))
                  (if (or (eq egcl.abi::*machine-target* :x64)
                          (and (eq egcl.abi::*machine-target* :aarch64)
                               (member kind '(:buffer-write :buffer-read))))
                      (let ((package (if out streams (world-input-package (session-world s)))))
                        (when (eq kind :buffer-open) (emit :poll))
                        (apply #'new :structure
                               (list kind (intern (if out "%OUTPUT" "%INPUT") package) nil)
                               args))
                      (constant nil))))
               ((and new-symbol (eq (car x) new-symbol))
                (destructuring-bind (name home) (inputs (cdr x) vars)
                  (emit :poll)
                  (new :structure '(:allocate :symbol nil) name home)))
               ((and (eq (car x) *instance-field*) (eq (second x) :primary-line))
                (apply #'new :structure (list :primary-line *instance-field* nil)
                       (inputs (cddr x) vars)))
               ((eq (car x) *instance-field*)
                (destructuring-bind (op index object) x
                  (declare (ignore op))
                  (let ((home (expr object vars)))
                    (cond ((eq index :class-or-nil)
                           (new :structure (list :class-or-nil *instance-field* 0) home))
                          (index (new :structure (list :read *instance-field* index) home))
                          (t (new :structure (list :test *instance-field* nil) home (constant t)))))))
               ((eq (car x) *structure-reader*)
                (expanded-expr (cons '%structure-ref (cdr x)) vars))
               ((eq (car x) *structure-test*)
                (expanded-expr (cons '%structure-p (cdr x)) vars))
               ((member (car x) '(%allocate-structure %structure-p %copy-structure
                                  %structure-ref %structure-set))
                (destructuring-bind (op layout &rest arguments) x
                  (let* ((kind (ecase op (%allocate-structure :allocate) (%structure-p :test)
                                      (%copy-structure :copy) (%structure-ref :read)
                                      (%structure-set :write)))
                         (index (when (member kind '(:read :write)) (pop arguments)))
                         (homes (inputs arguments vars)))
                    (cond
                      ((and helper-slot (not (eq kind :allocate)))
                       ;; Installed functions can outlive the set of known
                       ;; descendants. Evaluate arguments once and only call
                       ;; the open-world helper on a layout miss.
                       (let* ((miss (gensym)) (done (gensym))
                              (slot (funcall helper-slot (list :layout-miss kind layout index)))
                              (hit (new :structure (list :test layout nil)
                                        (first homes) (constant t)))
                              (dst next))
                         (incf next)
                         (emit :branch-nil hit miss)
                         (when (eq kind :copy) (emit :poll))
                         (emit :copy dst (if (eq kind :test) hit
                                             (apply #'new :structure (list kind layout index) homes)))
                         (emit :jump done)
                         (emit :label miss)
                         (emit :copy dst (apply #'new :call slot homes))
                         (emit :label done)
                         dst))
                      (t
                       (when (eq kind :test) (setf homes (append homes (list (constant t)))))
                       (when (member kind '(:allocate :copy)) (emit :poll))
                       (apply #'new :structure (list kind layout index) homes))))))
               ((and diagnostic (eq (car x) diagnostic))
                (destructuring-bind (text) (cdr x)
                  (new :format 0 (constant 0) (expr text vars))))
               ((member (car x) text-ops)
                (let ((homes (inputs (cddr x) vars)))
                  (emit :poll)
                  (apply #'new :format (second x) homes)))
               ((eq (car x) *format-plan*)
                ;; With exactly one conversion and one argument, pass
                ;; its literal surroundings directly without a rest list.
                (let* ((plan (second x))
                       (prefix (and (stringp (car plan)) (car plan)))
                       (tail (if prefix (cdr plan) plan))
                       (suffix (cdr tail))
                       (one (and (cdddr x) (null (cddddr x))
                                 (member (car tail) '(:d :f :a :s))
                                 (or (null suffix) (and (stringp (car suffix)) (null (cdr suffix))))
                                 (intern "%FORMAT-ONE" streams))))
                  (if (and one (slot-for (list one)))
                      (expr (list one (third x) (fourth x) (list 'quote (car tail))
                                  prefix (car suffix)) vars)
                      (expr (list* (intern "%RUN-PLAN" streams) (third x)
                                   (list 'quote plan) (cdddr x)) vars))))
               ((eq (car x) *tag-test*)
                (new :tag-test (expr (second x) vars) (constant t) (third x)))
               ((predicate-kind x)
                (destructuring-bind (arg)
                    (if (eq (car x) (standard-name s "FUNCALL")) (cddr x) (cdr x))
                  (new :tag-test (expr arg vars) (constant t) (predicate-kind x))))
               ((eq (car x) *fixnum-test*)
                (destructuring-bind (value low high) (cdr x)
                  (new :fixnum-test (expr value vars) (constant t) low high)))
               ((eq (car x) (standard-name s "LISP-IMPLEMENTATION-TYPE"))
                (when (cdr x) (error "LISP-IMPLEMENTATION-TYPE takes no arguments"))
                (constant (target-implementation-type)))
               ((scoped-p (car x)) (scoped x vars nil))
               ((eq (car x) (standard-name s "MULTIPLE-VALUE-LIST"))
                (destructuring-bind (producer) (cdr x)
                  (save-expanded (expand-source producer env) vars)
                  (packet-list 1)))
               ((eq (car x) 'nth-value)
                (destructuring-bind (index producer) (cdr x)
                  ;; A producer can assign the variable that supplied INDEX.
                  (let ((saved (new :copy (expr index vars))))
                    (save-expanded (expand-source producer env) vars)
                    (new :nth-value saved))))
               ((eq (car x) (standard-name s "MULTIPLE-VALUE-BIND")) (value-binding x vars nil))
               ((and rest-home (eq (car x) (standard-name s "APPLY"))
                     (= (length x) 3) (eq (third x) (second rest-tail)))
                (let ((dst (prog1 next (incf next))))
                  (packet-call (second x) (cddr x) vars t dst)
                  dst))
               ((or (member (car x) control-operators) (spread-call-p x))
                (save-expanded x vars)
                (let ((home (prog1 next (incf next))))
                  (bind-fresh-results (list home))
                  home))
               ((eq (car x) (standard-name s "VALUES"))
                ;; Only the primary is wanted. These inline divisions have
                ;; no effects, so do not compute an unused remainder.
                (let ((hs (inputs (if (cdr x)
                                      (cons (second x)
                                            (remove-if (lambda (form)
                                                         (and (consp form)
                                                              (or (eq (car form) *division-remainder*)
                                                                  (and (eq (car form) *divide-immediate*)
                                                                       (symbolp (fourth form))))))
                                                       (cddr x))))
                                  vars)))
                  (or (first hs) (constant nil))))
               ((eq (car x) 'the)
                (destructuring-bind (spec form) (cdr x)
                  (let* ((check (the-assertion spec)) (value (expr form vars)))
                    (when check (assert-interval value check))
                    value)))
               ((eq (car x) 'quote) (constant (second x)))
               ((member (car x) '(let let*)) (binding x vars))
               ((eq (car x) 'progn) (forms (cdr x) vars))
               ((eq (car x) 'if) (conditional x vars))
               ((binary-order-p x)
                (let ((no (gensym)) (done (gensym)) (dst (prog1 next (incf next))))
                  (order-branch x vars no)
                  (emit :copy dst (constant t))
                  (emit :jump done)
                  (emit :label no)
                  (emit :copy dst (constant nil))
                  (emit :label done)
                  dst))
               ((counted-p (car x)) (counted-form x vars nil))
               ((eq (car x) pinned-index)
                (unless (= (length x) 2) (error "PINNED-SYMBOL-INDEX needs a symbol"))
                (new :symbol-cell 8 (expr (second x) vars)))
               ((and float-sqrt (eq (car x) float-sqrt))
                (unless (= (length x) 2) (error "TRY-FLOAT-SQRT needs one argument"))
                (new :process-env 45 (expr (second x) vars)))
               ((eq (car x) float-control)
                (apply #'new :process-env 34 (inputs (cdr x) vars)))
               ((and foreign-operation (eq (car x) foreign-operation))
                (apply #'new :process-env 35 (inputs (cdr x) vars)))
               ((and atomic-operation (eq (car x) atomic-operation))
                (apply #'new :process-env 43 (inputs (cdr x) vars)))
               ((and socket-operation (eq (car x) socket-operation))
                (apply #'new :process-env 36 (inputs (cdr x) vars)))
               ((and request-gc (eq (car x) request-gc))
                (new :process-env 41 (expr (second x) vars))
                (emit :poll)
                (constant nil))
               ((and weak-reference (eq (car x) weak-reference))
                (apply #'new :process-env 42 (inputs (cdr x) vars)))
               ((and closure-capture (eq (car x) closure-capture))
                (apply #'new :process-env 40 (inputs (cdr x) vars)))
               ((and copy-instance (eq (car x) copy-instance))
                (apply #'new :process-env 44 (inputs (cdr x) vars)))
               ((and crypto-block (eq (car x) crypto-block))
                (apply #'new :process-env 39 (inputs (cdr x) vars)))
               ((and inflate (eq (car x) inflate))
                (apply #'new :process-env 38 (inputs (cdr x) vars)))
               ((and clock (eq (car x) clock))
                (apply #'new :process-env 37 (inputs (cdr x) vars)))
               ((and make-packed (eq (car x) make-packed))
                (unless (= (length x) 4) (error "MAKE-PACKED-VECTOR needs size, code and initial value"))
                (let ((args (inputs (cdr x) vars)))
                  (setf vectors t)
                  (emit :poll)
                  (apply #'new :vector-call :packed args)))
               ((and packed-kind (eq (car x) packed-kind))
                (unless (= (length x) 2) (error "PACKED-VECTOR-KIND needs a vector"))
                (new :vector-call :packed-kind (expr (second x) vars)))
               ((and make-base-string (eq (car x) make-base-string))
                (unless (= (length x) 3) (error "MAKE-BASE-STRING needs a length and a byte"))
                (let ((args (inputs (cdr x) vars)))
                  (setf vectors t)
                  (emit :poll)
                  (apply #'new :vector-call :base-string args)))
               ((and base-storage (eq (car x) base-storage))
                (unless (= (length x) 2) (error "BASE-STRING-STORAGE-P needs a string"))
                (new :install-code 9 (expr (second x) vars)))
               ((and equal-octets (eq (car x) equal-octets))
                (unless (member (length x) '(5 7))
                  (error "EQUAL-OCTETS needs vectors, start, count and optionally second start and mask"))
                (apply #'new :install-code 7 (inputs (cdr x) vars)))
               ((and hash-characters (eq (car x) hash-characters))
                (unless (= (length x) 3)
                  (error "HASH-CHARACTERS needs a string and a count"))
                (apply #'new :install-code 6 (inputs (cdr x) vars)))
               ((or (eq (car x) copy-octets) (eq (car x) copy-characters) (eq (car x) equal-characters))
                (unless (= (length x) 6)
                  (error "~S needs two sequences with offsets and a count" (car x)))
                (apply #'new :install-code (cond ((eq (car x) copy-octets) 2)
                                                  ((eq (car x) copy-characters) 4)
                                                  (t 5))
                       (inputs (cdr x) vars)))
               ((member (car x) thread-ops)
                (let ((result (apply #'new :process-env 33 (inputs (cdr x) vars))))
                  (when (member (second x) '(6 17 25 40)) (emit :poll))
                  result))
               ((and (eq (car x) run-worker) (null (cddr x)) (world-condition-package (session-world s)))
                ;; The worker has its own dynamic environment, so an
                ;; unhandled error there cannot reach the caller's handlers
                ;; or toplevel. %WORKER-CALL catches it in the box at the
                ;; worker's base; the caller then signals it again itself.
                (let ((thunk (gensym "THUNK")) (box (gensym "BOX")) (value (gensym "VALUE")))
                  (expr `(,(standard-name s "LET*") ((,thunk ,(second x))
                                                     (,box (,(standard-name s "LIST") nil))
                                                     (,value (,run-worker
                                                              (,(standard-name s "LAMBDA") ()
                                                               (,(condition-symbol s "%WORKER-CALL") ,box ,thunk))
                                                              :raw)))
                           (if (,(standard-name s "EQ") ,value ,box)
                               (,(standard-name s "ERROR") (,(standard-name s "CAR") ,box))
                               ,value))
                        vars)))
               ((eq (car x) run-worker)
                ;; The buffer helper only stages a request. Transfer the
                ;; heap at the mapped poll and consume the rooted result.
                (destructuring-bind (thunk &optional raw) (cdr x)
                  (declare (ignore raw))
                  (new :process-env 31 (expr thunk vars))
                  (emit :poll)
                  (new :process-env 32)))
               ((eq (car x) adler)
                (unless (= (length x) 5)
                  (error "ADLER32-BLOCK needs octets, start, end and checksum"))
                (apply #'new :install-code 1 (inputs (cdr x) vars)))
               ((eq (car x) installer)
                (unless (member (length x) '(3 5))
                  (error "INSTALL-CODE needs code, pools and optional section bounds"))
                (apply #'new :install-code 0 (inputs (cdr x) vars)))
               ((member (car x) env-ops)
                (apply #'new :process-env (position (car x) env-ops) (inputs (cdr x) vars)))
               ((member (car x) cell-ops)
                (apply #'new :symbol-cell (position (car x) cell-ops) (inputs (cdr x) vars)))
               ((member (car x) key-ops)
                (apply #'new :key-call (position (car x) key-ops) (inputs (cdr x) vars)))
               ;; A failed library precondition signals a TYPE-ERROR that
               ;; handlers can catch, as a failed check in user code does,
               ;; not a runtime failure that ends the thread.
               ((and (member (car x) require-ops) (world-condition-package (session-world s)))
                (let ((value (gensym "REQUIRED")))
                  ;; Like the primitive, return the checked value.
                  (expr `(let ((,value ,(second x)))
                           (if ,value ,value ,(require-failure s (second x))))
                        vars)))
               ((member (car x) require-ops)
                (new :vector-call :require (expr (second x) vars)))
               ((member (call-name s x) vector-functions)
                (let* ((op (call-name s x))
                       (name (concatenate 'string "%" (symbol-name op)))
                       (homes (inputs (if (eq (car x) (standard-name s "FUNCALL"))
                                          (cddr x) (cdr x)) vars)))
                  (if (member op (list (standard-name s "BIT") (standard-name s "SBIT")))
                      (bit-access name homes nil)
                      (library-call name homes))))
               ((member (call-name s x) array-operators)
                (let* ((op (call-name s x))
                       (reader (and (md-array-library) (array-reader-helper s op)))
                       (args (if (eq (car x) (standard-name s "FUNCALL")) (cddr x) (cdr x))))
                  (cond (reader (expr (cons reader args) vars))
                        ((eq op (standard-name s "VECTOR")) (vector-call :elements args vars))
                        ((eq op (standard-name s "MAKE-ARRAY")) (make-array-call args vars nil))
                        ((eq op (standard-name s "MAKE-STRING")) (make-array-call args vars t))
                        ((eq op (standard-name s "ROW-MAJOR-AREF"))
                         (destructuring-bind (array index) args
                           (destructuring-bind (owner subscript) (inputs (list array index) vars)
                             (checked-access :aref owner subscript))))
                        ((eq op (standard-name s "SVREF"))
                         (destructuring-bind (vector index) args
                           (destructuring-bind (owner subscript) (inputs (list vector index) vars)
                             (checked-access :svref owner subscript))))
                        (t (destructuring-bind (sequence) args
                             (let ((src (expr sequence vars)))
                               (if (eq op (standard-name s "LENGTH"))
                                   (if (and double-arrays (member (cdr (assoc sequence vars)) double-arrays))
                                       (new :array-size src)
                                       (sequence-length src))
                                   (new :array-size src))))))))
               ((eq (car x) 'setq)
                ;; Keep SETQ a special operator. Lower through the same
                ;; symbol-macro and lexical places as SETF, in source order.
                (let ((args (cdr x)))
                  (when (oddp (length args)) (error "Unpaired SETQ variable"))
                  (loop for (name value) on args by #'cddr do
                    (unless (symbolp name) (error "Invalid SETQ variable ~S" name)))
                  (expr (cons (standard-name s "SETF") args) vars)))
               ((eq (car x) (standard-name s "SETF"))
                (destructuring-bind (place rhs) (cdr x)
                  (when (and (consp place) (member (car place) *composed-accessors*))
                    (unless (= (length place) 2) (error "Invalid accessor place ~S" place))
                    (setf place (transform-accessor place env)))
                  (when (and packages (consp place))
                    (cond ((and (eq (car place) (standard-name s "DOCUMENTATION"))
                                (not (world-resident (session-world s))))
                           (destructuring-bind (object kind) (cdr place)
                             (return-from expanded-expr-1
                               (named-call (list (intern "%STORE-DOCUMENTATION" packages)
                                                 object kind rhs) vars nil))))
                          ((or (member (car place) *ordinal-accessors*)
                               (member (car place) '(car cdr rest nth)))
                           (let* ((op (car place))
                                  (writer (if (member op '(cdr rest)) "%WRITE-CDR" "%WRITE-CAR"))
                                  (cell (if (eq op 'nth)
                                            (cons 'nthcdr (cdr place))
                                            (destructuring-bind (arg) (cdr place)
                                              (if (member op *ordinal-accessors*)
                                                  (accessor-cell op arg) arg)))))
                             (return-from expanded-expr-1
                               (expr (if diagnostic
                                         ;; The primitive store leaves a non-cons to a
                                         ;; fatal runtime code. Test it inline and signal.
                                         (let ((c (gensym "CELL")) (v (gensym "VALUE")))
                                           (list (standard-name s "LET*") (list (list c cell) (list v rhs))
                                                 (list (standard-name s "IF") (list (standard-name s "CONSP") c)
                                                       (list (intern writer packages) c v)
                                                       (list (standard-name s "ERROR")
                                                             (list (standard-name s "QUOTE") (standard-name s "TYPE-ERROR"))
                                                             :datum c :expected-type
                                                             (list (standard-name s "QUOTE") (standard-name s "CONS"))))))
                                         (list (intern writer packages) cell rhs))
                                     vars))))
                          ((eq (car place) (standard-name s "GET"))
                           (destructuring-bind (symbol key &optional default) (cdr place)
                             (return-from expanded-expr-1
                               (named-call (list (intern "%PUTPROP" packages) symbol key default rhs)
                                           vars nil))))
                          ((eq (car place) (standard-name s "SYMBOL-PLIST"))
                           (destructuring-bind (symbol) (cdr place)
                             (return-from expanded-expr-1
                               (named-call (list (intern "%SET-PLIST" packages) symbol rhs) vars nil))))))
                  (when (and (consp place) (eq (car place) (standard-name s "SYMBOL-VALUE")))
                    (destructuring-bind (symbol) (cdr place)
                      (return-from expanded-expr-1
                        (named-call (list (standard-name s "SET") symbol rhs) vars nil))))
                  (when (and (consp place) (eq (car place) (standard-name s "SLOT-VALUE")))
                    (destructuring-bind (object name) (cdr place)
                      (return-from expanded-expr-1
                        ;; A constant slot name caches its offset at the site.
                        (named-call (if (and (consp name) (eq (car name) 'quote) (consp (cdr name))
                                             (null (cddr name)) (symbolp (second name)))
                                        (list (mop-symbol s "%WRITE-SLOT-AT") object name rhs
                                              (list 'quote (make-symbol "SLOT-OFFSET")))
                                        (list (mop-symbol s "%WRITE-SLOT") object name rhs))
                                    vars nil))))
                  (when (and (consp place) (eq (car place) (standard-name s "FIND-CLASS"))
                             (world-mop-package (session-world s)))
                    ;; The writer ignores the optional arguments' values,
                    ;; but their forms run between NAME and the new value.
                    (destructuring-bind (name &optional errorp environment) (cdr place)
                      (return-from expanded-expr-1
                        (named-call (list (mop-symbol s "%SET-FIND-CLASS") name
                                          (list (standard-name s "PROGN") errorp environment rhs))
                                    vars nil))))
                  (when (and hashes (consp place) (eq (car place) (standard-name s "GETHASH")))
                    (destructuring-bind (key table &optional default) (cdr place)
                      (return-from expanded-expr-1
                        (named-call (list (intern "%PUT" hashes) key table default rhs) vars nil))))
                  (when (and (consp place)
                             (member (car place) (list (standard-name s "BIT") (standard-name s "SBIT"))))
                    ;; Snapshot even the last subscript before evaluating RHS.
                    (let ((args (inputs (append (cdr place) (list rhs)) vars)))
                      (return-from expanded-expr-1
                        (bit-access (if (eq (car place) (standard-name s "BIT")) "%SET-BIT" "%SET-SBIT")
                                    args t))))
                  (when (and sequences (consp place) (eq (car place) (standard-name s "ELT")))
                    (destructuring-bind (seq index) (cdr place)
                      (return-from expanded-expr-1
                        (named-call (list (intern "%SET-ELT" sequences) seq index rhs) vars nil))))
                  (when (and (consp place) (eq (car place) (standard-name s "FILL-POINTER")))
                    (destructuring-bind (v) (cdr place)
                      (return-from expanded-expr-1 (library-call "%SET-FILL" (inputs (list v rhs) vars)))))
                  (when (and (consp place)
                             (member (car place) (list (standard-name s "CHAR")
                                                       (standard-name s "SCHAR"))))
                    (destructuring-bind (array index) (cdr place)
                      (return-from expanded-expr-1
                        (vector-call (if (eq (car place) (standard-name s "SCHAR")) :schar-store :char-store)
                                     (list array index rhs) vars))))
                  (when (and (consp place) (eq (car place) (standard-name s "ROW-MAJOR-AREF"))
                             (md-array-library))
                    (destructuring-bind (array index) (cdr place)
                      (let ((a (gensym "ARRAY")) (i (gensym "INDEX")) (value (gensym "VALUE")))
                        (return-from expanded-expr-1
                          (expr `(,(standard-name s "LET*") ((,a ,array) (,i ,index) (,value ,rhs))
                                  (,(intern "%MD-SET-ROW-MAJOR-AREF" (md-array-library)) ,a ,i ,value))
                                vars)))))
                  (when (and (consp place) (eq (car place) (standard-name s "AREF"))
                             (not (eql (length (cdr place)) 2)) (md-array-library))
                    ;; The array, then the subscripts, then the value.
                    (let ((temps (loop for arg in (cdr place) collect (gensym "ARG")))
                          (value (gensym "VALUE")))
                      (return-from expanded-expr-1
                        (expr `(,(standard-name s "LET*")
                                (,@(mapcar #'list temps (cdr place)) (,value ,rhs))
                                (,(intern (if (eql (length temps) 3) "%MD-SET-AREF2" "%MD-SET-AREF")
                                          (md-array-library))
                                 ,(first temps) ,value ,@(rest temps)))
                              vars))))
                  (when (and (consp place)
                             (member (car place) (list (standard-name s "AREF")
                                                       (standard-name s "ROW-MAJOR-AREF")
                                                       (standard-name s "SVREF"))))
                    (destructuring-bind (array index) (cdr place)
                      (return-from expanded-expr-1
                        (vector-call (if (eq (car place) (standard-name s "SVREF")) :svstore :store)
                                     (list array index rhs) vars))))
                  (when (and (consp place) (symbolp (car place)))
                    (let* ((writer (list (standard-name s "SETF") (car place)))
                           (slot (and (or (gethash writer (session-functions s))
                                          (and helper-slot (gethash writer (session-helpers s))))
                                      (if (functionp slots) (funcall slots writer)
                                          (assoc writer slots :test #'equal)))))
                      ;; A writer defined later, such as a class accessor
                      ;; in a following file, is found at run time.
                      (unless slot
                        (let ((temps (loop for arg in (cdr place) collect (gensym "ARG")))
                              (value (gensym "VALUE")))
                          (return-from expanded-expr-1
                            (expr `(,(standard-name s "LET*")
                                    (,@(mapcar #'list temps (cdr place)) (,value ,rhs))
                                    (,(standard-name s "FUNCALL")
                                     (,(standard-name s "FDEFINITION") ',writer)
                                     ,value ,@temps))
                                  vars))))
                      ;; Evaluate and save the place before evaluating the new value.
                      (let ((saved (loop for arg in (cdr place) collect (new :copy (expr arg vars)))))
                        (return-from expanded-expr-1
                          (apply #'new :call (cdr slot) (expr rhs vars) saved)))))
                  (let ((dst (or (assoc place vars)
                                 (and (or (globally-special-p s place)
                                          (and (free-variable-p place)
                                               (progn (check-variable-lock s place "Assigning")
                                                      (note-undefined-variable s place) t)))
                                      (list place :special (symbol-index s place))))))
                    (unless dst (error "Unsupported seed place ~S" place))
                    (let ((src (expr rhs vars)))
                      (dolist (check (cdr (assoc place (environment-integer-assertions env))))
                        (assert-interval src check))
                      (cond ((consp (cdr dst))
                             (if helper-slot
                                 (new :symbol-cell 1 (new :symbol (third dst)) src)
                                 (emit :write-special src (third dst)))
                             src)
                            ((functionp (cdr dst)) (emit :cell-store (resolve (cdr dst)) src) src)
                            (t
                             (let ((counter (assoc (cdr dst) active-counters)))
                               (when counter (setf (cdr counter) nil)))
                             (emit :copy (cdr dst) src)
                             (when lift (push (list nil :update-cell (cdr dst)) ops))
                             (lexical-value (cdr dst))))))))
               ;; Expose the checked primitive for declared integer operands
               ;; and double array reads. Keep generic overflow handling.
               ((and (or types double-arrays) (eq (car x) (standard-name s "*"))
                     (= (length x) 3) (not (member (car x) (environment-notinline env)))
                     (not (member (car x) (environment-shadowed env)))
                     (or (and types (simple-fixnum-p (second x) vars)
                              (simple-fixnum-p (third x) vars))
                         (and double-arrays
                              (every (lambda (form)
                                       (and (consp form) (eq (car form) (standard-name s "AREF"))
                                            (member (cdr (assoc (second form) vars)) double-arrays)))
                                     (cdr x)))))
                (apply #'checked-access :rational-product (inputs (cdr x) vars)))
               ((eq (car x) *literal-test*)
                (destructuring-bind (octets value) (cdr x)
                  (new :literal-test (expr value vars) (second octets))))
               ((eq (car x) *fixnum-divide*)
                (destructuring-bind (kind value divisor) (cdr x)
                  (destructuring-bind (a b) (inputs (list value divisor) vars)
                    (new :fixnum-divide a b kind))))
               ((eq (car x) *division-remainder*)
                ;; X - Q*D is exact and stays between zero and D.
                (destructuring-bind (x q d) (inputs (cdr x) vars)
                  (checked-access :sub x (checked-access :integer-product q d))))
               ((eq (car x) *bit-measure*)
                (destructuring-bind (kind value) (cdr x)
                  (new :bit-measure (expr value vars) kind)))
               ((eq (car x) *divide-immediate*)
                (destructuring-bind (kind divisor value) (cdr x)
                  (new :divide-immediate (expr value vars) (list kind divisor))))
               ((assoc (car x) numeric-primitives)
                (let ((op (cdr (assoc (car x) numeric-primitives))))
                  (if (member op '(:words-double :make-complex :rational-divide :rational-product :integer-product :real-compare :ash-right :try-ash :logior :logxor :u16le))
                      (destructuring-bind (low high) (cdr x)
                        (let ((words (inputs (list low high) vars)))
                          (when (member op '(:words-double :make-complex)) (emit :poll))
                          (if (member op '(:rational-product :integer-product :rational-divide :real-compare :logior :logxor)) (apply #'checked-access op words)
                              (apply #'new op words))))
                      (destructuring-bind (arg) (cdr x)
                        (if (member op '(:rational-numerator :rational-denominator))
                            (checked-access op (expr arg vars))
                            (new op (expr arg vars)))))))
               ;; CLHS 3.3.4: NOTINLINE forbids open coding. Every standard
               ;; operator the clauses below inline is an ordinary call then.
               ((and (member (car x) (environment-notinline env))
                     (member (car x) (list 'car 'cdr 'cons 'list '+ '-
                                           (standard-name s "LIST*") (standard-name s "AREF")
                                           (standard-name s "CHAR") (standard-name s "SCHAR")
                                           (standard-name s "LOGAND") (standard-name s "CODE-CHAR")
                                           (standard-name s "CHAR-CODE"))))
                (named-call x vars nil))
               ((eq (car x) (standard-name s "CODE-CHAR"))
                (destructuring-bind (arg) (cdr x)
                  (checked-access :code-char (expr arg vars))))
               ((eq (car x) (standard-name s "CHAR-CODE"))
                (destructuring-bind (arg) (cdr x)
                  (checked-access :char-code (expr arg vars))))
               ((and (eq (car x) (standard-name s "LOGAND")) (/= (length x) 3))
                (named-call x vars nil))
               ((and (member (car x) '(+ -)) (/= (length x) 3))
                ;; Evaluate every argument before arithmetic, preserving
                ;; earlier reads when a later argument writes their homes.
                (let ((args (inputs (cdr x) vars))
                      (op (if (eq (car x) '+) :add :sub)))
                  (cond ((null args)
                         ;; Let the ordinary arity check signal PROGRAM-ERROR
                         ;; when a nullary subtraction actually runs.
                         (if (eq op :add) (constant 0) (named-call x vars nil)))
                        ;; Adding to or subtracting from integer zero loses
                        ;; the sign of floating zero. Keep the numeric check
                        ;; and put the factor where range analysis expects it.
                        ((null (cdr args))
                         (checked-access :rational-product
                                         (first args) (constant (if (eq op :add) 1 -1))))
                        (t (reduce (lambda (a b) (checked-access op a b)) args)))))
               ((member (car x) (list '+ '- (standard-name s "AREF")
                                      (standard-name s "CHAR") (standard-name s "SCHAR")
                                      (standard-name s "LOGAND")))
                (destructuring-bind (a b) (cdr x)
                  (let* ((lhs (expr a vars))
                         (save (and (consp b) (not *elide-snapshots*) (new :copy lhs)))
                         (prior ops)
                         (rhs (expr b vars)))
                    ;; A lexical SETF writes a preexisting home with :COPY.
                    ;; Only snapshot an operand when lowering the RHS actually
                    ;; emitted such a write. Never expand the RHS twice.
                    (when (and *elide-snapshots*
                               (loop for tail on ops until (eq tail prior)
                                     thereis (and (eq :copy (second (car tail)))
                                                  (eql (operand lhs) (third (car tail))))))
                      (let ((later (ldiff ops prior)))
                        (setf ops prior save (new :copy lhs) ops (nconc later ops))))
                    (let ((left (or save lhs)))
                      (cond ((eq (car x) '+) (checked-access :add left rhs))
                            ((eq (car x) '-) (checked-access :sub left rhs))
                            ((eq (car x) (standard-name s "LOGAND")) (checked-access :logand left rhs))
                            ((eq (car x) (standard-name s "AREF")) (checked-access :aref left rhs))
                            ((eq (car x) (standard-name s "SCHAR")) (checked-access :schar left rhs))
                            (t (checked-access :char left rhs)))))))
               ((member (car x) '(car cdr))
                (destructuring-bind (src) (cdr x)
                  (checked-access (if (eq (car x) 'car) :car :cdr) (expr src vars))))
               ((eq (car x) 'cons)
                (destructuring-bind (a d) (cdr x)
                  (let ((home (apply #'new :cons (inputs (list a d) vars))))
                    (push home pairs)
                    home)))
               ((and (cdr x) (eq (car x) (standard-name s "LIST*")))
                ;; Evaluate and snapshot left to right. The last input is
                ;; the shared tail, including for the one-argument case.
                (reduce (lambda (a d) (new :cons a d)) (inputs (cdr x) vars)
                        :from-end t))
               ((eq (car x) 'list)
                (let ((inputs (inputs (cdr x) vars)))
                  (reduce (lambda (a d) (new :cons a d)) inputs
                          :from-end t :initial-value (constant nil))))
               ((computed-call-p x) (computed-call x vars nil))
               (t (named-call x vars nil))))
           (inputs (actuals vars)
             (loop for (arg . more) on actuals
                   for h = (expr arg vars)
                   collect (if more (new :copy h) h)))
           (result-slot (form)
             ;; Direct comparisons, arithmetic, array and list operations produce one
             ;; value when a function reference installs a callable body.
             ;; Keep their specialized lowering in result position too.
             (unless (and (consp form)
                          (or (binary-order-p form)
                              (and (inline-eq-p (car form)) (= (length form) 3))
                              (member (car form) '(+ - car cdr))
                              (and (cdr form) (eq (car form) (standard-name s "LIST*")))
                              (member (car form) array-operators)
                              (and (or (eq (car form) (standard-name s "LOGAND"))
                                       (eq (car form) (standard-name s "AREF")))
                                   (= (length form) 3)))
                          (not (member (car form) (environment-notinline env))))
               (slot-for form)))
           (slot-for (x)
             (let ((name (call-name s x)))
               (when (or (eq name slice-op) (eq name alist-op) (eq name buffer-op) (member name text-ops) (eq name diagnostic))
                 (return-from slot-for nil))
               (when (eq name (standard-name s "FMAKUNBOUND"))
                 (setf (session-function-removal-p s) t))
               (setf name (or (library-binding s name) name))
               (when (and name (not (member name thread-ops)) (not (eq name run-worker)) (not (eq name pinned-index)) (not (eq name installer))
                          (not (member name (list float-control float-sqrt foreign-operation atomic-operation socket-operation request-gc weak-reference closure-capture copy-instance crypto-block inflate clock make-packed packed-kind make-base-string base-storage copy-octets copy-characters equal-characters equal-octets hash-characters adler))) (not (eq name new-symbol)) (not (member name cell-ops)) (not (member name env-ops))
                          (not (assoc name numeric-primitives))
                          (not (member name require-ops)) (not (member name key-ops))
                          (not (member name '(%allocate-structure %structure-p %copy-structure
                                              %structure-ref %structure-set)))
                          ;; Private operators must reach EXPR even in tail or
                          ;; multiple-value position. They have no call slot.
                          (not (member name (list *tag-test* *fixnum-test* *literal-test* *bit-measure*
                                                  *divide-immediate* *fixnum-divide* *division-remainder*
                                                  *format-plan* *structure-test* *structure-reader* *instance-field*))))
                 (or (if (functionp slots) (funcall slots name)
                         (assoc name slots :test #'equal))
                     (and primitive-slot (eq (car x) (standard-name s "FUNCALL"))
                          (funcall primitive-slot name))))))
           (computed-call-p (x)
             (and (consp x)
                  (or (and (consp (car x)) (eq (caar x) 'lambda))
                      (and (eq (car x) (standard-name s "FUNCALL"))
                           (cdr x) (not (call-name s x))))))
           (resolve-designator (target)
             ;; Standalone user code has no resident resolver. Resolve a
             ;; symbol after argument evaluation while its identity is still
             ;; available to UNDEFINED-FUNCTION. The native miss code alone
             ;; cannot supply CELL-ERROR-NAME to a handler.
             (when resolve-symbols
               (let ((done (gensym))
                     (slot (slot-for (list (standard-name s "SYMBOL-FUNCTION")))))
                 (emit :branch-nil (new :tag-test target (constant t) :symbol) done)
                 (emit :copy target (new :call (cdr slot) target))
                 (emit :label done)))
             ;; Both callers snapshot the designator in a private home.
             ;; A function is already callable. Preserve the helper lookup
             ;; and ordinary invocation errors for all other designators.
             (when helper-slot
               (let ((resolve (gensym)) (done (gensym)))
                 (emit :branch-nil (new :tag-test target (constant t) :function) resolve)
                 (emit :jump done)
                 (emit :label resolve)
                 (let ((slot (funcall helper-slot :resolve)))
                   (if (eq egcl.abi::*machine-target* :x64)
                       ;; The resolver, probe and fallback outputs never
                       ;; overlap. Preserve the designator until a hit.
                       ;; Copy in each arm: RESULT is then written before
                       ;; it is read in both regions and never crosses the
                       ;; join, so PACK-LOCAL-HOMES can share its slot.
                       (let ((miss (gensym))
                             (result (new :function slot)))
                         (emit :symbol-cell result 14 target result)
                         (emit :branch-nil result miss)
                         (emit :copy target result)
                         (emit :jump done)
                         (emit :label miss)
                         (emit :call result slot target)
                         (emit :copy target result))
                       (emit :copy target (new :call slot target))))
                 (emit :label done)))
             target)
           (computed-call (x vars save)
             (let ((link (and local-links (symbolp (car x)) (assoc (second x) local-links))))
               (when (and link (<= (length (cddr x)) egcl.abi::+stack-argument-limit+))
                 ;; SAVE-INVOKE retains the poll and tail jump when
                 ;; all values are forwarded. SAVE-CALL would rebuild
                 ;; a named inline continuation and keep a return PC.
                 (let* ((slot (funcall (cdr link)))
                        (fn (when save (new :function slot)))
                        (args (inputs (cddr x) vars)))
                   (return-from computed-call
                     (if save (apply #'emit :save-invoke nil fn args)
                         (apply #'new :call slot args))))))
             ;; Snapshot the designator before any argument can rebind it.
             (let* ((call (if (consp (car x)) x (cdr x)))
                    ;; LIVE-GENERIC-ENTRY calls a cached function with
                    ;; NIL and unmodified lexical arguments. No subsequent
                    ;; form can rebind an earlier operand. INVOKE still
                    ;; checks the callable tag on the indirect path.
                    (direct (and generic-entry (every #'symbolp call)))
                    (fn (expr (first call) vars))
                    (local (and local-bodies (consp fn) (eq (car fn) :lexical)
                                (assoc (cdr fn) local-bodies)))
                    (designator (if (or direct local) fn (new :copy fn)))
                    (args (if direct
                              (loop for arg in (rest call) collect (expr arg vars))
                              (inputs (rest call) vars)))
                    (target (if (or direct local) designator (resolve-designator designator))))
               (cond ((> (length args) egcl.abi::+stack-argument-limit+)
                      (apply #'emit :save-values args)
                      (dispatch-packets 1 nil target)
                      (unless save (new :bind-values)))
                     (save (apply #'emit :save-invoke nil target args))
                     (t (prog1 (apply #'new :invoke target args)
                          (when (member (car x) (environment-notinline env))
                            (push id notinline)))))))
           (named-call (x vars save)
             (let* ((slot (slot-for x))
                    (actuals (if (eq (car x) (standard-name s "FUNCALL"))
                                 (cddr x) (cdr x))))
               ;; A writer can have a live FDEFINITION without a direct
               ;; linkage slot. Evaluate #'(SETF name) before the arguments.
               (when (and (not slot) helper-slot (world-resident (session-world s))
                          (consp (call-name s x)) (eq (car (call-name s x)) (standard-name s "SETF")))
                 (return-from named-call (computed-call x vars save)))
               ;; In user code a standard function EGCL does not define yet is
               ;; called through its symbol, so the call signals
               ;; UNDEFINED-FUNCTION when it runs, not when it compiles.
               (when (and (not slot) diagnostic (symbolp (call-name s x))
                          (world-resident (session-world s)))
                 (return-from named-call
                   (computed-call (list* (standard-name s "FUNCALL")
                                         (list (standard-name s "QUOTE") (call-name s x))
                                         actuals)
                                  vars save)))
               (unless slot
                 ;; Keep failure reporting independent of the list printer.
                 (flet ((head (item)
                          (dotimes (i 3) (when (consp item) (setf item (car item))))
                          (if (symbolp item) item :non-symbol)))
                   (error "Unknown seed callee ~S in ~S (operator ~S, argument ~S)"
                          (head (call-name s x)) (head (if (consp name) (second name) name))
                          (head x) (head (second x)))))
               ;; File imports supply a guarded binary leaf. Evaluate the
               ;; arguments once, before observing the current definition.
               (when (and file-body helper-slot (session-inline-imports s) (= (length actuals) 2))
                 (let* ((callee (call-name s x))
                        (base (if (consp callee) (second callee) callee))
                        (package (symbol-package base))
                        (entry (and package
                                    (not (member callee (environment-notinline env) :test #'equal))
                                    (gethash (list (package-name package) (symbol-name base)
                                                   (consp callee))
                                             (session-inline-imports s)))))
                   (when (member (first entry) '(:add :sub))
                     (let* ((args (inputs actuals vars))
                            (guard (funcall helper-slot (list* :inline callee entry)))
                            (hit (gensym)) (done (gensym))
                            (result next))
                       (incf next)
                       (emit :branch-eq (new :function (cdr slot)) (new :function guard) hit)
                       (if save (apply #'emit :save-call nil (cdr slot) args)
                           (apply #'emit :call result (cdr slot) args))
                       (emit :jump done)
                       (emit :label hit)
                       (let ((value (apply #'checked-access (first entry) args)))
                         (if save (emit :save-values value) (emit :copy result value)))
                       (emit :label done)
                       (return-from named-call result)))))
               ;; Resolve the four standard function designators without
               ;; constructing a host function or modifying the source form.
               (when (eq (call-name s x) (standard-name s "MAKE-HASH-TABLE"))
                 (setf actuals (copy-list actuals))
                 (loop for pair on actuals by #'cddr
                       when (and (eq (first pair) :test)
                                 (or (member (second pair) '(#'eq #'eql #'equal) :test #'equal)
                                     (equal (second pair) (list 'function (standard-name s "EQUALP")))))
                       do (setf (second pair) (list 'quote (second (second pair))))))
               (when (and (eq egcl.abi::*machine-target* :x64)
                          (eq (car x) (standard-name s "ELT"))
                          (= (length actuals) 2)
                          (not (member (car x) (environment-notinline env))))
                 ;; A byte, including zero, is always true. On a miss
                 ;; reuse both evaluated arguments for the Lisp call.
                 (let* ((args (inputs actuals vars))
                        (result (apply #'new :vector-call :try-octet args))
                        (slow (gensym)) (done (gensym)))
                   (emit :branch-nil result slow)
                   (emit :jump done)
                   (emit :label slow)
                   (apply #'emit :call result (cdr slot) args)
                   (emit :label done)
                   (return-from named-call (if save (emit :save-values result) result))))
               ;; For a primary quotient only, round up by adding the
               ;; low-bit mask before a signed shift. The checked range
               ;; keeps that sum a fixnum, even for negative dividends.
               (when (and (not save) (eq (car x) (standard-name s "CEILING"))
                          (not (member (car x) (environment-notinline env)))
                          (not (member (car x) (environment-shadowed env)))
                          (= (length actuals) 2)
                          (typep (second actuals) '(integer 2 4611686018427387903))
                          (zerop (logand (second actuals) (1- (second actuals)))))
                 (let* ((divisor (second actuals)) (mask (1- divisor))
                        (value (expr (first actuals) vars))
                        (slow (gensym)) (done (gensym))
                        (test (new :fixnum-test value (constant t) -4611686018427387904
                                   (- 4611686018427387903 mask))))
                   (emit :branch-nil test slow)
                   (let* ((sum (new :add value (constant mask)))
                          (result (new :ash-right sum (constant (integer-length mask)))))
                     (emit :jump done)
                     (emit :label slow)
                     (emit :call result (cdr slot) value (constant divisor))
                     (emit :label done)
                     (return-from named-call result))))
               (prog1 (cond ((> (length actuals) egcl.abi::+stack-argument-limit+)
                             (apply #'emit :save-values (inputs actuals vars))
                             (dispatch-packets 1 (cdr slot))
                             (unless save (new :bind-values)))
                            (save (apply #'emit :save-call nil (cdr slot) (inputs actuals vars)))
                            (t (apply #'new :call (cdr slot) (inputs actuals vars))))
                 (when (and save (eq (second (car ops)) :save-call)
                            (replaceable-callee-p (call-name s x) (environment-policy env)))
                   (push id tail-calls))
                 (when (member (call-name s x) (environment-notinline env) :test #'equal)
                   (push id notinline)))))
           (spread-call-p (form)
             (let ((name (call-name s form)))
               (or (eq name (standard-name s "VALUES-LIST"))
                   (eq name (standard-name s "APPLY")))))
           (save-spread (args vars)
             ;; INPUTS snapshots each primary before evaluating the next
             ;; form. The final list contributes all its elements.
             (unless args (error "APPLY requires a final list"))
             (let ((homes (inputs args vars)))
               (spread-homes (butlast homes) (new :copy (car (last homes))))))
           (spread-homes (prefix cursor)
             (let ((head (gensym)) (done (gensym)))
               (apply #'emit :save-values prefix)
               (let ((start (car ops)))
                 (emit :label head)
                 (emit :extend-values cursor cursor)
                 (emit :branch-nil cursor done)
                 (emit :poll)
                 (emit :jump head)
                 (emit :label done)
                 start)))
           (dispatch-packets (groups slot &optional target)
             (let ((head (gensym)) (done (gensym)))
               (emit :label head)
               (emit :branch-nil (new :pack-arguments groups) done)
               (emit :poll)
               (emit :jump head)
               (emit :label done)
               (if target (emit :invoke-packet groups target) (emit :combine-values groups slot))))
           (forward-rest (target cursor primary)
             ;; A mutable rest variable can be rebound, shortened or
             ;; extended between calls. Inspect its current value each time.
             (let ((slow (gensym)) (single (gensym)) (done (gensym)) (before ops))
               (emit :branch-nil (new :tag-test cursor (constant t) :cons) slow)
               (emit :branch-nil (new :cdr cursor) single)
               (emit :jump slow)
               (emit :label single)
               (let* ((arg (new :car cursor))
                      (guard (nreverse (ldiff ops before))))
                 (resolve-designator target)
                 (emit (if primary :invoke :save-invoke) primary target arg)
                 (emit :jump done)
                 (emit :label slow)
                 (let ((start (spread-homes nil cursor)))
                   (push (list cursor guard slow single arg start) forwards)))
               (resolve-designator target)
               (dispatch-packets 1 nil target)
               (when primary (emit :bind-values primary))
               (emit :label done)))
           (packet-call (function forms vars spread &optional primary)
             (let* ((designator (expand-source function env))
                    (name (and (consp designator) (member (car designator) '(function quote))
                               (= (length designator) 2) (second designator)))
                    (identity (eq name (standard-name s "VALUES")))
                    (build-list (eq name 'list))
                    (slot (and name (symbolp name) (not (or identity build-list))
                               ;; A quoted symbol names a run-time binding.
                               ;; An absent binding must not fail at link time.
                               (not (and resolve-symbols (eq (car designator) 'quote)
                                         (not (gethash name resolve-symbols))))
                               (slot-for (list name))))
                    (target (unless (or identity build-list slot)
                              (new :copy (expanded-expr designator vars))))
                    (groups (if spread 1 (length forms))))
               (when (and target spread rest-home (consp forms) (null (cdr forms))
                          (eq (car forms) (second rest-tail)))
                 (return-from packet-call
                   (forward-rest target (new :copy (expr (car forms) vars)) primary)))
               (if spread
                   (save-spread forms vars)
                   (dolist (producer forms)
                     (save-expanded (expand-source producer env) vars)))
               ;; Snapshot the designator before the arguments, but look
               ;; up a symbol only after their side effects are complete.
               (when target (resolve-designator target))
               (cond (build-list (emit :save-values (packet-list groups)))
                     ;; A single producer already owns the complete result.
                     ((and identity (= groups 1)))
                     ((or slot target) (dispatch-packets groups (cdr slot) target))
                     (t (emit :combine-values groups nil)))
               (when primary (emit :bind-values primary))))
           (tagbody-effects (xs vars)
             (let* ((names (remove-if #'consp xs))
                    (labels (loop repeat (length names) collect (gensym)))
                    (outer tags))
               (unless (and (every (lambda (x) (or (integerp x) (symbolp x))) names)
                            (= (length names) (length (remove-duplicates names))))
                 (error "Invalid TAGBODY tags ~S" names))
               (when names
                 (setf targets t)
                 (let ((key (apply #'new :push-tags labels)))
                   (loop for tag in names for i from 0 for label in labels
                         do (push (list tag key i label) tags))))
               (dolist (form xs)
                 (if (consp form) (for-effect form vars)
                     (progn (emit :label (fourth (assoc form tags))) (emit :poll))))
               (setf tags outer)
               (when names (emit :pop-target))))
           (packet-list (groups)
             ;; Producers ran left to right. Draining each packet from
             ;; the end lets CONS restore that order without reversal.
             (let ((result (constant nil)))
               (when (plusp groups)
                 (let ((item next) (present (1+ next)))
                   (incf next 2)
                   (loop repeat groups do
                     (let ((head (gensym)) (done (gensym)))
                       (emit :label head)
                       (emit :pop-value item present)
                       (emit :branch-nil present done)
                       (emit :cons result item result)
                       (emit :poll)
                       (emit :jump head)
                       (emit :label done)
                       (emit :bind-values)))))
               result))
           (save-forms (xs vars)
             (dolist (x (butlast xs)) (for-effect x vars))
             (save-expanded (expand-source (car (last xs)) env) vars))
           (checked-results (form vars context)
             (destructuring-bind (spec source) (cdr form)
               (let ((check (the-assertion spec)))
                 (cond ((not check) (in-context (list source) vars context))
                       (t
                        (save-forms (list source) vars)
                        ;; Check only the primary after all values have been evaluated.
                        ;; Static result homes need no packet round trip.
                        (cond ((eq (second (car ops)) :save-values)
                               (let ((homes (cddr (pop ops))))
                                 (assert-interval (or (car homes) (constant nil)) check)
                                 (apply #'emit (if (eq context :return) :return :save-values) homes)))
                              (t
                               ;; Keep unknown counts and secondary values in the
                               ;; published packet across the primary type check.
                               (assert-interval (new :peek-primary) check)
                               (when (eq context :return) (emit :return-saved)))))))))
           (save-expanded (x vars)
             (with-source x (lambda () (save-expanded-0 x vars))))
           (save-expanded-0 (x vars)
             ;; Every normal successor has exactly one published packet.
             ;; A transfer bypasses the normal pop through the cold dispatcher.
             (let ((op (and (consp x) (car x))))
               (cond
                 ((scoped-p op) (scoped x vars :save))
                 ((eq op (standard-name s "MULTIPLE-VALUE-BIND")) (value-binding x vars :save))
                 ((eq op (standard-name s "BLOCK"))
                  (destructuring-bind (name &rest forms) (cdr x)
                    (check-type name symbol)
                    (let ((landing (gensym)))
                      (setf targets t)
                      (push (cons name (new :push-block landing)) blocks)
                      (save-forms forms vars)
                      (pop blocks)
                      (emit :pop-target)
                      (emit :label landing))))
                 ((eq op (standard-name s "RETURN-FROM"))
                  (destructuring-bind (name &optional result) (cdr x)
                    (let ((target (assoc name blocks)))
                      (unless target (error "Unknown block ~S" name))
                      (save-expanded (expand-source result env) vars)
                      (emit :return-from (resolve (cdr target))))))
                 ((eq op (standard-name s "TAGBODY"))
                  (tagbody-effects (cdr x) vars)
                  (emit :save-values (constant nil)))
                 ((eq op (standard-name s "GO"))
                  (destructuring-bind (name) (cdr x)
                    (let ((target (assoc name tags)))
                      (unless target (error "Unknown tag ~S" name))
                      (emit :go (resolve (second target)) (third target)))))
                 ((eq op (standard-name s "CATCH"))
                  (destructuring-bind (tag &rest forms) (cdr x)
                    (let ((landing (gensym)))
                      (emit :push-catch (expr tag vars) landing)
                      (save-forms forms vars)
                      (emit :pop-catch)
                      (emit :label landing))))
                 ((eq op (standard-name s "THROW"))
                  (destructuring-bind (tag result) (cdr x)
                    (let ((key (new :copy (expr tag vars))))
                      (save-expanded (expand-source result env) vars)
                      (emit :throw key))))
                 ((eq op (standard-name s "PROGV"))
                  (destructuring-bind (symbols values &rest body) (cdr x)
                    (let ((slot (and (eq egcl.abi::*machine-target* :x64)
                                     (slot-for (list (intern "%PROGV-NAMES" packages))))))
                      (if slot
                          (let* ((mapcar (standard-name s "MAPCAR"))
                                 (reader (standard-name s "SYMBOL-VALUE"))
                                 (current (and (consp values) (eq (car values) mapcar)
                                               (= (length values) 3)
                                               (named-designator (list 'function mapcar) env)
                                               (eq (named-designator (second values) env) reader)
                                               (not (member mapcar (environment-notinline env)))
                                               (not (member reader (environment-notinline env)))))
                                 (source (if current (third values) values)))
                            (destructuring-bind (names vals) (inputs (list symbols source) vars)
                              (let ((empty (gensym)) (start (gensym)) (done (gensym)))
                                ;; Both list expressions have run. The probe either
                                ;; installs the complete scope or leaves it untouched.
                                ;; Give the fallback a home for the saved second input.
                                (when current
                                  (let ((slow (gensym)) (list-var (gensym)))
                                    (let ((check (gensym)) (probe (gensym)))
                                      (emit :branch-nil names check)
                                      (emit :jump probe)
                                      (emit :label check)
                                      (emit :branch-nil vals start)
                                      (emit :jump slow)
                                      (emit :label probe))
                                    (emit :branch-nil (new :try-rebind vals names) slow)
                                    (emit :jump start)
                                    (emit :label slow)
                                    (setf vals (expr (list mapcar (second values) list-var)
                                                     (acons list-var (new :copy vals) vars)))))
                                (emit :branch-nil names empty)
                                (emit :bind-lists vals (new :call (cdr slot) names vals))
                                (emit :jump start)
                                (emit :label empty)
                                (new :vector-call :require (new :tag-test vals (constant t) :list))
                                (emit :label start)
                                (save-forms body vars)
                                (emit :branch-nil names done)
                                (emit :end-progv)
                                (emit :label done))))
                          (progn
                            (emit :bind-progv
                                  (named-call (list (intern "%PROGV-BINDINGS" packages) symbols values) vars nil))
                            (save-forms body vars)
                            (emit :end-progv))))))
                 ((eq op (standard-name s "UNWIND-PROTECT"))
                  (destructuring-bind (protected &rest cleanup) (cdr x)
                    (let ((landing (gensym)))
                      (emit :push-cleanup landing)
                      (save-expanded (expand-source protected env) vars)
                      (emit :begin-cleanup)
                      (emit :label landing)
                      (dolist (action cleanup) (expr action vars))
                      (emit :end-cleanup))))
                 ((spread-call-p x)
                  (let ((args (if (eq op (standard-name s "FUNCALL")) (cddr x) (cdr x))))
                    (if (eq (call-name s x) (standard-name s "APPLY"))
                        (destructuring-bind (function &rest forms) args
                          (packet-call function forms vars t))
                        (destructuring-bind (source) args
                          (save-spread (list source) vars)))))
                 ((eq op (standard-name s "MULTIPLE-VALUE-CALL"))
                  (destructuring-bind (function &rest producers) (cdr x)
                    (packet-call function producers vars nil)))
                 ((eq op (standard-name s "MULTIPLE-VALUE-PROG1"))
                  (destructuring-bind (producer &rest cleanup) (cdr x)
                    (save-expanded (expand-source producer env) vars)
                    (dolist (action cleanup) (expr action vars))))
                 ((eq op (standard-name s "VALUES"))
                  (apply #'emit :save-values (inputs (cdr x) vars)))
                 ((counted-p op) (counted-form x vars :save))
                 ((eq op 'the) (checked-results x vars :save))
                 ((eq op 'progn) (save-forms (cdr x) vars))
                 ((member op '(let let*)) (binding x vars :save))
                 ((eq op 'if)
                  (destructuring-bind (test yes &optional no) (cdr x)
                    (let ((else (gensym)) (done (gensym)))
                      (branch-if-false test vars else)
                      (save-expanded (expand-source yes env) vars)
                      (emit :jump done)
                      (emit :label else)
                      (save-expanded (expand-source no env) vars)
                      (emit :label done))))
                 ((computed-call-p x) (computed-call x vars t))
                 ((result-slot x) (named-call x vars t))
                 (t (emit :save-values (expanded-expr x vars))))))
           (optional-source (index init supplied)
             (lambda (scope)
               (let ((missing (gensym)) (done (gensym)))
                 ;; At the upper bound a supplied last argument can
                 ;; skip its initializer directly. Rest and key calls
                 ;; may have more arguments than positional homes.
                 (cond ((and (not (or supplied keys rest-tail)) (= (1+ index) (1- arity)))
                        (emit :branch-eq (constant (1+ index)) (1- arity) done))
                       (t
                        ;; The entry check already excludes counts below
                        ;; MINIMUM. Only later defaults need an inequality.
                        (emit (if (= index minimum) :branch-eq :exit-ge)
                              (constant index) (1- arity) missing)
                        (when supplied (emit :copy supplied (constant t)))
                        (emit :jump done)
                        (emit :label missing)))
                 (emit :copy index (expr init scope))
                 (when supplied (emit :copy supplied (constant nil)))
                 (emit :label done)
                 index)))
           (key-parameters ()
             (let ((specs (cdr keys)) (seen nil))
               (loop for spec in (if (eq (car (last specs)) '&allow-other-keys)
                                     (butlast specs) specs)
                     collect
                     (destructuring-bind (head &optional init (flag nil flag-p))
                         (if (symbolp spec) (list spec) spec)
                       (destructuring-bind (key var)
                           (if (consp head) head
                               (list (intern (symbol-name (check-var head)) :keyword) head))
                         (check-type key symbol)
                         ;; An implicit &KEY or DEFSTRUCT keyword can be
                         ;; absent from every source literal. Readers must
                         ;; still recover the symbol used by the callee.
                         (when (keywordp key)
                           (setf (gethash (symbol-name key) (world-keywords (session-world s))) key))
                         (when (member key seen) (error "Repeated keyword parameter ~S" key))
                         (push key seen)
                         (list key (check-var var) init (when flag-p (check-var flag))
                               (constant nil) (constant nil)))))))
           (key-source (home present init)
             (lambda (scope)
               (let ((missing (gensym)) (done (gensym)))
                 (emit :branch-nil present missing)
                 (emit :jump done)
                 (emit :label missing)
                 (emit :copy home (expr init scope))
                 (emit :label done)
                 home)))
           (scan-keys (parameters)
             ;; Drain from right to left. Overwriting on each match gives
             ;; the leftmost occurrence priority, including :ALLOW-OTHER-KEYS.
             (let* ((allow (eq (car (last keys)) '&allow-other-keys))
                    (control (assoc :allow-other-keys parameters))
                    (allowed (or (fifth control) (unless allow (constant nil))))
                    (unknown (unless allow (constant nil)))
                    (rest (when rest-tail (constant nil)))
                    (truth (constant t))
                    (value next) (key (1+ next)) (present (+ next 2))
                    (head (gensym)) (done (gensym)) (matched (gensym))
                    (invalid (gensym)) (valid (gensym)))
               (incf next 3)
               (emit :label head)
               (emit :pop-value value present)
               (emit :branch-nil present done)
               (emit :pop-value key present)
               (emit :branch-nil present invalid)
               (when rest
                 (dolist (item (list value key))
                   (emit :cons rest item rest)
                   (emit :poll)))
               (let ((cases (loop for p in parameters
                                  collect (list (first p) (fifth p) (sixth p) (gensym)))))
                 (unless (or allow control)
                   (push (list :allow-other-keys allowed nil (gensym)) cases))
                 (dolist (case cases)
                   (emit :branch-eq key (constant (first case)) (fourth case)))
                 (unless allow (emit :copy unknown truth))
                 (emit :jump matched)
                 (loop for (nil dst flag label) in cases do
                   (emit :label label)
                   (emit :copy dst value)
                   (when flag (emit :copy flag truth))
                   (emit :jump matched)))
               (emit :label matched)
               (emit :jump head)
               (emit :label done)
               (unless allow
                 (emit :branch-nil unknown valid)
                 (emit :branch-nil allowed invalid))
               (emit :jump valid)
               (emit :label invalid)
               (emit :check-end truth)
               (emit :label valid)
               (emit :bind-values)
               rest))
           (function-body ()
             ;; Install each binding only after its initializer has run.
             ;; A supplied-p variable is visible to the next initializer.
             (mapc #'check-var required)
             (let ((bindings (reverse required))
                   (sources (reverse (loop for i below (length required) collect i))))
               (loop for spec in (cdr marker) for i from (length required) do
                 (destructuring-bind (var &optional init (flag nil flag-p))
                     (if (symbolp spec) (list spec) spec)
                   (let ((supplied (when flag-p (prog1 next (incf next)))))
                     (push (check-var var) bindings)
                     (push (optional-source i init supplied) sources)
                     (when flag-p
                       (push (check-var flag) bindings)
                       (push supplied sources)))))
               (let* ((parameters (and keys (key-parameters)))
                      (rest (and keys (scan-keys parameters))))
                 (when rest-tail
                   (unless (= 2 (length rest-tail)) (error "Expected one rest parameter in ~S" args))
                   (push (check-var (second rest-tail)) bindings)
                   (push (or rest (lambda (scope)
                                    (declare (ignore scope))
                                    (let ((before ops))
                                      (setf rest-home (packet-list 1)
                                            rest-ops (ldiff ops before))
                                      rest-home))) sources))
                 (loop for (nil var init flag home present) in parameters do
                   (push var bindings)
                   (push (key-source home present init) sources)
                   (when flag
                     (push flag bindings)
                     (push present sources))))
               (unless (= (length bindings) (length (remove-duplicates bindings)))
                 (error "Duplicate parameter in ~S" args))
               ;; &AUX introduces sequential LET* bindings. Each one may
               ;; shadow a parameter or an earlier auxiliary variable.
               (dolist (spec (cdr aux))
                 (check-var (if (consp spec) (car spec) spec)))
               (setf bindings (nreconc bindings (cdr aux)))
               (let ((cleanup (binding-specials body bindings)))
                 (binding-body (list* 'let* bindings body) outer-vars
                               (if cleanup :save :return) (nreverse sources) (or local-name (not nested)))
                 (when cleanup (emit :return-saved)))))
           (finish-forms (body vars)
             ;; Keep the result context through nested tail forms. Each IF
             ;; arm returns directly, so their value counts may differ.
             (dolist (form (butlast body)) (for-effect form vars))
             (let* ((form (expand-source (car (last body)) env))
                    (op (and (consp form) (car form))))
               (cond
                 ((eq op (standard-name s "VALUES"))
                  (apply #'emit :return (inputs (cdr form) vars)))
                 ((scoped-p op) (scoped form vars :return))
                 ((eq op (standard-name s "MULTIPLE-VALUE-BIND")) (value-binding form vars :return))
                 ((counted-p op) (counted-form form vars :return))
                 ((eq op 'the) (checked-results form vars :return))
                 ((eq op 'progn) (finish-forms (cdr form) vars))
                 ((eq op 'if)
                  (destructuring-bind (test yes &optional no) (cdr form)
                    (let ((else (gensym)))
                      (branch-if-false test vars else)
                      (finish-forms (list yes) vars)
                      (emit :label else)
                      (finish-forms (list no) vars))))
                 ((or (member op control-operators) (spread-call-p form)
                      (computed-call-p form) (result-slot form)
                      (and (member op '(let let*)) (binding-specials (cddr form) (second form))))
                  (save-expanded form vars)
                  (emit :return-saved))
                 ((member op '(let let*)) (binding form vars :return))
                 (t (emit :return (expanded-expr form vars))))))
           (macro-body ()
             ;; The expander takes a whole form and an environment.
             (let* ((tail (member-if (lambda (x) (member x '(&rest &body))) args))
                    (fixed (if tail (ldiff args tail) args))
                    (vars (append fixed (cdr tail))))
               (when (and tail (/= (length tail) 2))
                 (error "Expected one rest variable in ~S" args))
               (mapc #'check-var vars)
               (unless (= (length vars) (length (remove-duplicates vars)))
                 (error "Duplicate parameter in ~S" args))
               (emit :require-cons 0)
               (let ((cursor (new :cdr 0)) (bindings nil))
                 (dolist (arg fixed)
                   (emit :require-cons cursor)
                   (push (cons arg (new :car cursor)) bindings)
                   (setf cursor (new :cdr cursor)))
                 (if tail
                     (push (cons (second tail) cursor) bindings)
                     (emit :check-end cursor))
                 (dolist (pair bindings)
                   (setf env (bind-variable env (car pair) :lexical)))
                 (setf env (apply-declarations env (declaration-specs body)))
                 (finish-forms body bindings)))))
        (flet ((importer (place) (lambda () (import-home place))))
          (dolist (pair outer-vars)
            (when (functionp (cdr pair)) (setf (cdr pair) (importer (cdr pair)))))
          (setf blocks (loop for (name . token) in outer-blocks collect (cons name (importer token)))
                tags (loop for (name token index) in outer-tags collect (list name (importer token) index))))
        (if macro-p (macro-body) (function-body))
        (when lift (finish-lexicals))
        (setf ops (nreverse ops))
        ;; Resolve implicit DEFUN blocks before classifying terminal
        ;; uses. The resident compiler sees saved packets until this step.
        (when targets (setf ops (lower-local-exits ops (lambda () (incf id)) notinline)))
        (when (and helper-slot (eq egcl.abi::*machine-target* :x64)
                   (find :bind-symbol ops :key #'second))
          (setf ops (group-special-bindings ops)))
        (when (or pairs vectors rest-home)
          (multiple-value-bind (rewritten size site peeled)
              (eliminate-temporaries ops next id arity pairs rest-home rest-ops 0 vectors
                (and rest-home
                     (loop for decl in (declaration-specs body)
                           thereis (and (eq (car decl) 'dynamic-extent)
                                        (member (second rest-tail) (cdr decl)))))
                ;; Keep the peeled argument in the register prefix and
                ;; leave optional default processing unchanged.
                (and (not marker) (<= arity 6) forwards))
            (when peeled
              (dolist (fact types)
                (when (>= (car fact) (1- arity)) (incf (car fact))))
              (incf arity))
            (setf ops rewritten next size rest-site site)))
        ;; Kept values need homes. Do not push a wide frame past T2's limit.
        (when (and spans (< next (- egcl.abi::+home-limit+ 64)))
          (multiple-value-setq (ops next)
            (reuse-loop-values ops next arity spans (lambda () (incf id))
                               (lambda (home) (list (incf id) :symbol home (symbol-index s t))))))
        (let ((core (make-core-function :name name :arity arity :minimum minimum
                                        :rest-p (not (null (or keys rest-tail))) :homes next
                                        :operations ops :stack-rest-site rest-site
                                        :trip-tests trip-tests :types types
                                        :notinline notinline :recovery nil :tail-calls tail-calls
                                        :debug-locals (unless (or cells captures pairs vectors rest-home)
                                                        debug-locals)
                                        :sources (nreverse source-marks))))
          ;; Private error paths introduce many short-lived temporaries.
          ;; Reuse their homes even when the uncompressed frame fits.
          (when check-labels
            (let ((internal (make-hash-table)))
              (dolist (label check-labels) (setf (gethash label internal) t))
              (if (and defer-pack captures)
                  (return-from lower-seed (values core (mapcar #'car captures) internal))
                  (pack-local-homes core internal))))
          (values core (mapcar #'car captures)))))))

(defun require-type-check (s form)
  ;; (VARIABLE . TYPE) when FORM only tests a variable's type, as
  ;; (TYPEP X 'TYPE) or a type predicate such as (LISTP X) does.
  (when (and (consp form) (symbolp (car form)) (consp (cdr form))
             (symbolp (second form)) (second form) (not (keywordp (second form)))
             (not (eq (second form) t)))
    (let ((op (car form)) (var (second form)))
      (cond ((and (member op (list 'typep (standard-name s "TYPEP")))
                  (consp (cddr form)) (null (cdddr form))
                  (consp (third form)) (eq (car (third form)) 'quote))
             (cons var (second (third form))))
            ((null (cddr form))
             (let ((type (cdr (assoc (symbol-name op)
                                     '(("LISTP" . "LIST") ("CONSP" . "CONS") ("SYMBOLP" . "SYMBOL")
                                       ("STRINGP" . "STRING") ("CHARACTERP" . "CHARACTER")
                                       ("FUNCTIONP" . "FUNCTION") ("INTEGERP" . "INTEGER")
                                       ("%INTEGERP" . "INTEGER") ("FLOATP" . "FLOAT") ("%FLOATP" . "FLOAT")
                                       ("RATIONALP" . "RATIONAL") ("%RATIONALP" . "RATIONAL")
                                       ("REALP" . "REAL") ("NUMBERP" . "NUMBER")
                                       ("SIMPLE-VECTOR-P" . "SIMPLE-VECTOR") ("VECTORP" . "VECTOR")
                                       ("%VECTORP" . "VECTOR") ("BIT-VECTOR-P" . "BIT-VECTOR")
                                       ("SIMPLE-BIT-VECTOR-P" . "SIMPLE-BIT-VECTOR")
                                       ("SIMPLE-STRING-P" . "SIMPLE-STRING") ("ARRAYP" . "ARRAY")
                                       ("HASH-TABLE-P" . "HASH-TABLE") ("%TABLE-P" . "HASH-TABLE")
                                       ("PACKAGEP" . "PACKAGE") ("KEYWORDP" . "KEYWORD")
                                       ("STREAMP" . "STREAM"))
                                     :test #'string=))))
               (when type (cons var (standard-name s type)))))))))

(defun require-failure (s test)
  ;; A failed library precondition. A lone type test of a variable
  ;; signals a TYPE-ERROR with the value and its expected type; any other
  ;; precondition reports the first checked value.
  (let* ((conjuncts (if (and (consp test) (member (car test) (list 'and (standard-name s "AND"))))
                        (cdr test) (list test)))
         (checks (loop for c in conjuncts
                       for check = (require-type-check s c)
                       when check collect (cons c check)))
         (fallback `(,(standard-name s "ERROR") ',(standard-name s "SIMPLE-TYPE-ERROR")
                     :datum ,(cadar checks) :expected-type nil
                     :format-control "Requirement ~S failed"
                     :format-arguments (list ',test))))
    ;; Several conjuncts are re-tested out of line by %REQUIREMENT-FAILURE.
    ;; Inline re-tests made bodies such as %ASH exceed the operation
    ;; budget for retaining library Core (PROFILE-LIBRARY-HELPER-P), which
    ;; kept them out of T2.
    (cond ((and checks (null (cdr conjuncts)))
           (destructuring-bind (form var . type) (first checks)
             (declare (ignore form))
             `(,(standard-name s "ERROR") ',(standard-name s "TYPE-ERROR")
               :datum ,var :expected-type ',type)))
          (checks
           `(,(condition-symbol s "%REQUIREMENT-FAILURE") ',test ',(mapcar #'cddr checks)
             ,@(mapcar #'cadr checks)))
          (t fallback))))

(defun primitive-adapter (s name &optional slots)
  ;; Only address-taken primitives need callable bodies. Keep the same
  ;; lambda binding, error edges and multiple-value ABI as user DEFUNs.
  (unless (standard-function-name-p s name)
    (return-from primitive-adapter nil))
  (let ((x (gensym)) (y (gensym)) (reader (and slots (array-reader-helper s name))))
    (flet ((body (args form &rest declarations)
             (lower-seed s (list* (standard-name s "DEFUN") name args
                                  (append declarations (list form)))
                         nil)))
      (cond ((eq name (standard-name s "VALUES"))
             ;; A rest entry already owns the arguments as a packet.
             (make-core-function :name name :arity 1 :minimum 0 :rest-p t :homes 1
                                 :operations '((1 :combine-values 1 nil) (2 :return-saved))))
            ((eq name (standard-name s "FUNCALL"))
             ;; A quoted FUNCALL, like any other designator, needs a
             ;; callable entry. Forward the rest list through APPLY.
             (body (list x '&rest y) (list (standard-name s "APPLY") x y)))
            ((eq name 'list) (body (list '&rest x) x))
            ((eq name (standard-name s "IDENTITY")) (body (list x) x))
            ((member name '(+ -))
             (let* ((setf (standard-name s "SETF"))
                    (fold `(progn
                             (,(standard-name s "LOOP") ,(make-symbol "WHILE") ,y
                              ,(make-symbol "DO")
                              (progn (,setf ,x (,name ,x (car ,y))) (,setf ,y (cdr ,y))))
                             ,x)))
               ;; The fold only walks the list, so the escape analysis can
               ;; keep a short one in the frame where the tier allows it.
               (if (eq name '+)
                   (body (list '&rest y)
                         `(if ,y
                              (let ((,x (car ,y)) (,y (cdr ,y)))
                                (if ,y ,fold (+ ,x)))
                              0)
                         `(declare (dynamic-extent ,y)))
                   (body (list x '&rest y) `(if ,y ,fold (- ,x)) `(declare (dynamic-extent ,y))))))
            ;; The global function cell also serves SYMBOL-FUNCTION,
            ;; FDEFINITION and calls through a symbol designator.
            (reader
             (let ((args (if (eq name (standard-name s "ARRAY-TOTAL-SIZE")) (list x) (list x y))))
               (lower-seed s (list (standard-name s "DEFUN") name args (cons reader args)) slots)))
            ((or (member name '(car cdr not))
                 (tag-kind s name #'second)
                 (member (symbol-name name) '("ODDP" "EVENP" "CHAR-CODE" "CODE-CHAR"
                                              "LENGTH" "ARRAY-TOTAL-SIZE") :test #'equal))
             (body (list x) (list name x)))
            ((and slots (eq name (standard-name s "AREF"))
                  (world-vector-package (session-world s)))
             ;; Keep rank one on the direct operation used by the compiler.
             (let ((md (intern "%MD-AREF" (world-vector-package (session-world s)))))
               (lower-seed s
                 `(,(standard-name s "DEFUN") ,name (,x &rest ,y)
                    (if (and ,y (not (cdr ,y)))
                        (,name ,x (car ,y))
                        (,(standard-name s "APPLY") (function ,md) ,x ,y)))
                 slots)))
            ;; Fixed-arity adapters use one subscript. Use the
            ;; direct operator in each adapter to preserve its checks.
            ((or (member name '(cons eq))
                 (member (symbol-name name)
                         '("AREF" "ROW-MAJOR-AREF" "SVREF" "CHAR" "SCHAR") :test #'equal))
             (body (list x y) (list name x y)))))))

(defun forward-result-calls (core)
  ;; No intervening cleanup, binding restoration or poll needs a saved
  ;; packet. The caller can pass every result through unchanged.
  (loop for tail on (core-function-operations core)
        for (call ret) = tail
        when (and (eq (second call) :save-call) (eq (second ret) :return-saved))
          do (setf (second call) :forward-call (cdr tail) (cddr tail)))
  core)

(defun link-structures (session cores &optional lookup
                        (first-id egcl.abi::+first-instance-layout+) instance-id)
  ;; Only link the executable copy. Retained IR keeps symbolic names.
  (let* ((failures (when lookup
                     (loop for op in '(:car :cdr :char-code :code-char :add :sub :logand :logior :logxor :rational-product :integer-product :rational-divide :rational-numerator :rational-denominator :real-compare :branch-real-ge :svref :aref :char :schar :store :svstore :char-store :schar-store)
                           for slot = (funcall lookup (guard-error-name session op))
                           when slot collect (cons op slot))))
         (sequence-error (and lookup (member egcl.abi::*machine-target* '(:x64 :s390x :aarch64 :ppc64le :wasm64))
                              (funcall lookup (guard-error-name session :length))))
         (reader-error (and lookup (eq egcl.abi::*machine-target* :x64)
                            (funcall lookup (condition-symbol session "%DECLARED-TYPE-ERROR"))))
         (layouts (session-layouts session))
         (order (coerce (session-layout-order session) 'list))
         (descendants (structure-descendants layouts order))
         (ids (make-hash-table))
         (fields (make-hash-table)))
    (labels ((constraint (slot)
               (let ((type (getf slot :type)))
                 ;; Other slot types are declarations the writers leave
                 ;; unchecked, as CLHS permits.
                 (unless (eq type t)
                   ;; Only the x64 structure emitter stores a raw suffix.
                   ;; Other emitters check the type but keep the tagged value.
                   (or (and (eq type (standard-name session "DOUBLE-FLOAT"))
                            (if (eq egcl.abi::*machine-target* :x64) :double :boxed-double))
                       (and (octet-vector-type-p session type) :octet-vector)
                       (target-fixnum-interval session type)))))
             (field (slot inherited)
               (let ((bounds (constraint slot)) (parent (cdr inherited)))
                 (when (and parent (not (equal bounds parent))
                            (not (and (consp parent) (consp bounds)
                                      (<= (first parent) (first bounds)
                                          (second bounds) (second parent)))))
                   (error "Widened inherited slot ~S" (getf slot :name)))
                 (cons (getf slot :read-only) bounds)))
             (variant (kind candidate index)
               ;; Partition each actual layout into a traced prefix and
               ;; an untraced suffix. Inherited accessors retain their
               ;; logical index even if a child adds more traced fields.
               (let* ((slots (gethash candidate fields))
                      (n (length slots)) (raw 0) (before 0))
                 (dotimes (i n)
                   (when (eq (cdr (aref slots i)) :double)
                     (incf raw)
                     (when (and index (< i index)) (incf before))))
                 (list (gethash candidate ids)
                       (case kind
                         (:copy (if (zerop raw) n (list n raw)))
                         ((:read :write)
                          (let* ((slot (aref slots index))
                                 (type (cdr slot))
                                 (physical (if (eq type :double) (+ (- n raw) before)
                                               (- index before))))
                            (cond ((and (eq kind :write) (car slot)) :read-only)
                                  ((plusp raw) (list :field physical type))
                                  ((eq kind :write) type))))))))
             (resolve (kind name index)
               (when (and instance-id (eq name *instance-field*))
                 (unless (or (and (member kind '(:test :primary-line)) (null index))
                             (and (eq kind :class-or-nil) (eql index 0))
                             (and (eq kind :read) (member index '(0 1))))
                   (error "Invalid instance field"))
                 (return-from resolve (list kind index (list (list instance-id nil)))))
               (when (and (eq name :symbol) (eq kind :allocate))
                 (return-from resolve (list kind egcl.abi::+symbol-layout+ '(nil nil))))
               (unless (gethash name ids) (error "Unknown layout ~S" name))
               (when (member kind '(:buffer-read :buffer-write :buffer-peek :buffer-nonspace :buffer-open))
                 ;; Keep the built-in stream layout in sync with the probe.
                 (let ((slots (getf (gethash name layouts) :slots))
                       (output (member kind '(:buffer-write :buffer-open))))
                   (assert (equal (mapcar (lambda (field) (symbol-name (getf field :name)))
                                          (if output slots (subseq slots 0 5)))
                                  (if output
                                      '("CHUNKS" "SIZE" "TARGET" "MID-LINE" "BUFFER" "CURSOR" "CAPACITY" "BASE")
                                      '("SOURCE" "START" "CURSOR" "END" "CLOSED"))))
                   (assert (every (lambda (pair) (and (null (car pair)) (null (cdr pair))))
                                  (gethash name fields)))
                   (return-from resolve (list kind (1+ (length slots)) (list (list (gethash name ids) nil))))))
               (if (eq kind :allocate)
                   (list kind (gethash name ids) (map 'list #'cdr (gethash name fields)))
                   ;; Retain the declared type even for inherited readers.
                   (list* kind index (loop for child in (gethash name descendants)
                                           collect (variant kind child index))
                          (when (and reader-error (eq kind :read))
                            (list (cons reader-error (symbol-index session name))))))))
      (loop for name in order for id from first-id
            for plan = (gethash name layouts)
            for inherited = (gethash (getf plan :parent) fields)
            do (check-type id (unsigned-byte 32))
               (when (and (< first-id #x40000000) (>= id #x40000000))
                 (error "Image layout range exhausted"))
               (setf (gethash name ids)
                     (let ((pkg (world-vector-package (session-world session))))
                       (if (and pkg (eq name (find-symbol "%VECTOR" pkg)))
                           (progn
                             (assert (equal (mapcar (lambda (slot) (symbol-name (getf slot :name)))
                                                    (getf plan :slots))
                                            '("STORAGE" "FILL" "ADJUSTABLE" "CAPACITY" "OFFSET")))
                             egcl.abi::+adjustable-vector-layout+)
                           id))
                     (gethash name fields)
                     (map 'vector (lambda (slot)
                                    (let ((i (getf slot :index)))
                                      (field slot (when (< i (length inherited))
                                                    (aref inherited i)))))
                          (getf plan :slots))))
      (loop for core across cores do
        (dolist (op (core-function-operations core))
          (case (second op)
            (:structure (setf (fourth op) (apply #'resolve (fourth op))))
            (:vector-call
             (when (and sequence-error (eq (fourth op) :length))
               (setf (fourth op) (cons :length sequence-error))))
            ;; Attach only after library discovery, including lifted bodies
            ;; and address-taken primitive adapters. Small units can omit it.
            ((:car :cdr :char-code :code-char :add :sub :logand :logior :logxor :rational-product :integer-product :rational-divide :rational-numerator :rational-denominator :real-compare :branch-real-ge :svref :aref :char :schar :store :svstore :char-store :schar-store)
             (let ((slot (cdr (assoc (second op) failures))))
               (when slot
                 (let ((roles (egcl.abi::core-contract-roles (egcl.abi::core-contract (second op)))))
                   ;; Skip the site and opcode plus all roles before the optional link.
                   (setf (cdr (nthcdr (length roles) op)) (list slot))))))))))))

(defun trip-profile-sites (core)
  (when (eq egcl.abi::*profile-t1* t)
    (let ((sites (make-hash-table)))
      (when (and (eq egcl.abi::*machine-target* :x64) (fboundp 'add-completed-trip-sites))
        (funcall 'add-completed-trip-sites core sites))
      (dolist (test (core-function-trip-tests core))
        (setf (gethash test sites) t))
      (and (plusp (hash-table-count sites)) sites))))

(defvar *helper-osr* nil)

(defun profiled-loop-headers (core)
  ;; A fixed frame without saved packets has a known import depth even
  ;; before CFG construction. Only a backward jump requests a checkpoint.
  (let ((ops (core-function-operations core)))
    (if (and (or *helper-osr* (eq egcl.abi::*profile-t1* :arithmetic))
             (member egcl.abi::*machine-target* '(:x64 :s390x :aarch64 :ppc64le))
             (null (core-function-minimum core))
             (not (core-function-rest-p core))
             (some (lambda (op) (eq (second op) :jump)) ops)
             (notany (lambda (op)
                       (eq (egcl.abi::core-contract-packet (egcl.abi::core-contract (second op)))
                           :push))
                     ops))
        (let ((labels (make-hash-table)) (heads (make-hash-table)))
          (loop for (id op label) in ops do
            (cond ((eq op :label) (setf (gethash label labels) id))
                  ((and (eq op :jump) (gethash label labels))
                   (setf (gethash label heads) t))))
          (loop for op in ops
                collect (if (and (eq (second op) :label) (gethash (third op) heads))
                            (list (first op) :osr-header (third op) 0 (gensym))
                            op)))
        ops)))

;; Shared accessor checks for the image builder and live T2.
(defun fixed-core-p (core arity)
  (and core (eql arity (core-function-arity core))
       (not (core-function-minimum core)) (not (core-function-rest-p core))))

(defun buffer-prefix (core count)
  ;; Recognize only a probe that immediately returns the character on
  ;; success. No code in the (possibly very large) failure arm is cloned.
  (when (and (fixed-core-p core count) (null (core-function-types core)))
    (let* ((ops (core-function-operations core))
           (writep (= count 2))
           (probe (if writep (second ops) (first ops)))
           (copy (if writep (first ops) (second ops)))
           (desc (fourth probe))
           (test (third ops))
           (result (fourth ops)))
      (when (and (eq (second probe) :structure)
                 (if writep (eq (car desc) :buffer-write)
                     (and (= count 3) (member (car desc) '(:buffer-read :buffer-nonspace))))
                 (eq (second copy) :copy)
                 (>= (third copy) count)
                 (>= (third probe) count)
                 (if writep
                     (and (eql (fourth copy) 1)
                          (equal (cddddr probe) (list (third copy) 0)))
                     (and (equal (cddddr probe) '(0))
                          (eql (fourth copy) (third probe))))
                 (eq (second test) :branch-nil)
                 (eql (third test) (if writep (third probe) (third copy)))
                 (equal (cdr result) (list :return (if writep 0 (third copy)))))
        desc))))

(defun instance-reader-descriptor (reader)
  (when (and reader (eql 1 (core-function-arity reader))
             (not (core-function-minimum reader)) (not (core-function-rest-p reader)))
    (let* ((ops (core-function-operations reader)) (op (first ops))
           (desc (fourth op)))
      (when (and (= 2 (length ops)) (eq :structure (second op))
                 (equal '(0) (cddddr op)) (eq :read (first desc))
                 (<= 0 (second desc))
                 (equal (cdadr ops) (list :return (third op))))
        desc))))

(defun x64-guard-binding (c slot miss &optional imported)
  ;; Compare the current callable in R11 with the original pinned by
  ;; the linker. Keep this sequence paired for the object verifier.
  ;; The helper arena can be outside RIP range. Reserve nine bytes for
  ;; the owner to expand this pair into two absolute loads and a CMP.
  (when imported (egcl.abi::octets c #x66 #x0f #x1f #x84 0 0 0 0 0))
  (egcl.abi::octets c #x4c #x8b #x1d)
  (egcl.abi::reference c 5 slot)
  (egcl.abi::octets c #x4c #x3b #x1d)
  (egcl.abi::reference c 6 (or imported (1+ slot)))
  (egcl.abi::octets c #x0f #x85)
  (egcl.abi::reference c 0 miss))

(defun x64-reader-layout (desc)
  (let ((variants (third desc)))
    (when (and variants (null (cdr variants)) (null (second (car variants))))
      (caar variants))))

(defun x64-writer-descriptor (core)
  ;; Admit only (SETF accessor) with an unrestricted, tagged slot.
  ;; A mixed layout, bounds check or read-only field has a payload.
  (when (and (fixed-core-p core 2) (null (core-function-types core)))
    (let* ((body (core-function-operations core))
           ;; The front end may snapshot the receiver before the value.
           (copy (and (eq (second (first body)) :copy) (first body)))
           (ops (if copy (cdr body) body)) (op (first ops)) (desc (fourth op)))
      (when (and (or (not copy) (and (eql (fourth copy) 1) (>= (third copy) 2)))
                 (= (length ops) 2) (eq (second op) :structure)
                 (equal (cddddr op) (list (if copy (third copy) 1) 0))
                 (eq (first desc) :write)
                 (typep (second desc) '(unsigned-byte 27))
                 (x64-reader-layout desc)
                 (equal (cdadr ops) (list :return (third op))))
        desc))))

(defun x64-linked-writer (c slot desc checked-layout &optional imported)
  ;; All failure edges precede the store and preserve RDI (new value)
  ;; and RSI (receiver) for the original mapped call.
  (let ((miss (gensym)) (hit (gensym)) (index (second desc))
        (layout (caar (third desc))) (bounds (second (first (third desc)))))
    (x64-guard-binding c slot miss imported)
    (when bounds
      (egcl.abi::octets c #x48 #x89 #xf8)
      (egcl.abi::emit-fixnum-guard c (first bounds) (second bounds) miss))
    (egcl.abi::octets c #x48 #x89 #xf0)
    (unless (eql checked-layout layout)
      (egcl.abi::check-rax-tag c egcl.abi::+instance-tag+ miss)
      (egcl.abi::octets c #x81 #x78 (- 256 egcl.abi::+instance-tag+))
      (egcl.abi::little c layout 4)
      (egcl.abi::octets c #x0f #x85)
      (egcl.abi::reference c 0 miss))
    ;; As in STORE-FIELD, a negative header size denotes a raw suffix.
    (egcl.abi::octets c #x81 #x78 (- 260 egcl.abi::+instance-tag+))
    (egcl.abi::little c (+ 2 index) 4)
    (egcl.abi::octets c #x0f #x8c)
    (egcl.abi::reference c 0 miss)
    ;; For a linked numeric update both old and new immediates have
    ;; no GC edges. All other writes need the usual deletion and card
    ;; barriers, including the first assignment to a typed slot.
    (let ((offset (- (* 8 (1+ index)) egcl.abi::+instance-tag+)))
      (when (and imported (< offset 128))
        (let ((barrier (gensym)))
          (if bounds
              (egcl.abi::octets c #xf6 #x40 offset egcl.abi::+fixnum-mask+)
              (egcl.abi::octets c #x4c #x8b #x58 offset #x49 #x09 #xfb
                                #x41 #xf6 #xc3 egcl.abi::+fixnum-mask+))
          (egcl.abi::octets c #x75)
          (egcl.abi::reference-short c barrier)
          (egcl.abi::octets c #x48 #x89 #x78 offset #x48 #x89 #xf8 #xe9)
          (egcl.abi::reference c 0 hit)
          (egcl.abi::mark-label c barrier))))
    (egcl.abi::octets c #x48 #x89 #xfa)
    (egcl.abi::emit-checked-field-store c (- (* 8 (1+ index)) egcl.abi::+instance-tag+) bounds)
    (egcl.abi::octets c #x48 #x89 #xd0 #xe9)
    (egcl.abi::reference c 0 hit)
    (egcl.abi::mark-label c miss)
    (cons :result hit)))

(defun x64-predicate-descriptor (core)
  ;; Return the actual symbol constant on a layout hit. Any miss must
  ;; take the original call, including tests for inherited layouts.
  (when (and (fixed-core-p core 1) (= (length (core-function-operations core)) 3))
    (destructuring-bind (truth test ret) (core-function-operations core)
      (let ((desc (fourth test)))
        (when (and (eq (second truth) :symbol) (plusp (third truth))
                   (eq (second test) :structure) (eq (first desc) :test)
                   (equal (cddddr test) (list 0 (third truth)))
                   (equal (cdr ret) (list :return (third test)))
                   (x64-reader-layout desc))
          (list :test (fourth truth) (third desc)))))))

(defun x64-linked-reader (c slot desc &optional checked-layout imported)
  ;; Only a single ordinary tagged field. Other layouts, raw fields
  ;; and redefinitions take the original mapped call with RDI untouched.
  (when (equal desc '(:read))
    (return-from x64-linked-reader (egcl.abi::emit-resident-read c)))
  (let ((layout (x64-reader-layout desc)))
    (when layout
      (let ((miss (gensym)) (hit (gensym)))
        (x64-guard-binding c slot miss imported)
        (unless (eql layout checked-layout)
          ;; LEA EAX,[RDI-tag] / TEST AL,mask
          (egcl.abi::octets c #x8d #x47 (- 256 egcl.abi::+instance-tag+)
                            #xa8 egcl.abi::+tag-mask+ #x0f #x85)
          (egcl.abi::reference c 0 miss)
          (egcl.abi::octets c #x81 #x7f (- 256 egcl.abi::+instance-tag+))
          (egcl.abi::little c layout 4)
          (egcl.abi::octets c #x0f #x85)
          (egcl.abi::reference c 0 miss))
        (if (eq (first desc) :test)
            (progn
              ;; After the last miss edge RDI is free. Load the symbol
              ;; into this tagged register before returning it in RAX.
              (egcl.abi::octets c #x48 #x8b #x3d)
              (egcl.abi::reference c 2 (second desc))
              (egcl.abi::octets c #x48 #x89 #xf8))
            (let ((offset (- (* 8 (1+ (second desc))) egcl.abi::+instance-tag+)))
              (if (< offset 128)
                  (egcl.abi::octets c #x48 #x8b #x47 offset)
                  (progn
                    (egcl.abi::octets c #x48 #x8b #x87)
                    (egcl.abi::little c offset 4)))))
        (egcl.abi::octets c #xe9)
        (egcl.abi::reference c 0 hit)
        (egcl.abi::mark-label c miss)
        hit))))

(defvar *image-accessors* nil)

(defun image-accessor-guard (core)
  ;; Only ordinary primary-result calls. An indirect call uses the same
  ;; operand position for a home, and a saved result needs a value count.
  ;; Prebuilt callers have no recovery entry. Miss at the actual call.
  (when (and *image-accessors* (not egcl.abi::*profile-t1*))
    (let ((sites nil))
      (dolist (op (core-function-operations core))
        (when (and (eq (second op) :call)
                   (not (member (first op) (core-function-notinline core))))
          (let* ((slot (fourth op)) (desc (aref *image-accessors* slot)))
            (when (and desc (= (length op) (if (eq :write (first desc)) 6 5)))
              (push (list (first op) slot desc) sites)))))
      (when sites
        (lambda (c id slot count &optional load)
          (let ((site (assoc id sites)))
            (when (and site (not load) (eql (second site) slot))
              (let ((desc (third site)))
                (if (eq (first desc) :write)
                    (when (= count 2) (x64-linked-writer c slot desc nil))
                    (when (= count 1) (x64-linked-reader c slot desc)))))))))))

;;; Shared Core recognition for bounded double-vector loops. The target
;;; emitter checks the layouts and handles arithmetic exceptions.
(defun integer-assertion-tail (ops)
  ;; Match one complete ASSERT-INTERVAL, including its private error
  ;; arm. Callers must check the tested home and both scratch writes.
  (when (nth 8 ops)
    (destructuring-bind (truth test branch jump miss type call failure done &rest rest) ops
      (when (and (eq (second truth) :symbol)
                 (eq (second test) :fixnum-test) (eq (second branch) :branch-nil)
                 (eq (second jump) :jump) (eq (second miss) :label)
                 (member (second type) '(:symbol :literal)) (eq (second call) :call)
                 (eq (second failure) :numeric-failure) (eq (second done) :label)
                 (eql (third truth) (fifth test)) (eql (third test) (third branch))
                 (eq (fourth branch) (third miss)) (eq (third jump) (third done))
                 (not (eq (third miss) (third done)))
                 (equal (cddddr call) (list (fourth test) (third type))))
        rest))))

(defun integer-entry-checks (core)
  ;; On a failed guard the original callee must run all checks in
  ;; source order, including constructing the expected type.
  (let ((ops (core-function-operations core)) (arity (core-function-arity core)) checks)
    (loop while (eq (second (car ops)) :symbol) do
      (let* ((rest (integer-assertion-tail ops)) (test (second ops)) (arg (fourth test)))
        (unless (and rest (< arg arity) (>= (third (car ops)) arity) (>= (third test) arity))
          (return-from integer-entry-checks nil))
        (push (list arg (sixth test) (seventh test)) checks)
        (setf ops rest)))
    (values ops (nreverse checks))))

#+egcl
(defun lower-double-map (core)
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-map nil))
  ;; The generated loop verifies all three layouts and lengths before
  ;; touching the destination. A miss takes the original scalar loop.
  ;; Keep declaration checks before the loop. Track the current value of
  ;; each temporary because the frontend may reuse a dead home for STORE
  ;; or the induction step. Never allow a write to an argument or bound.
  (let* ((ops (core-function-operations core)) (tail (integer-entry-checks core))
         (arity (core-function-arity core)) (id 0) (chunk (gensym))
         limit i defs)
    (labels ((check (ok) (unless ok (return-from lower-double-map nil)))
             (take (op)
               (let ((row (pop tail))) (check (eq (second row) op)) row))
             (source (home)
               (if (or (< home arity) (eql home i)) home
                   (cdr (assoc home defs))))
             (bind (dst value)
               (check (and value (>= dst arity) (not (eql dst limit)) (not (eql dst i))))
               (push (cons dst value) defs))
             (copies ()
               (loop while (eq (second (car tail)) :copy) for row = (pop tail)
                     do (bind (third row) (source (fourth row)))))
             (array-input (row)
               (let ((array (source (fourth row))))
                 (check (and (integerp array) (< array arity)
                             (eql (source (fifth row)) i)))
                 array))
             (new (op &rest args) (list* (incf id) op args)))
      (let* ((size (when (eq (second (car tail)) :array-size) (pop tail)))
             (bound (take :copy)) (zero (take :constant)))
        ;; The bound is an argument or the LENGTH of one. The emitted
        ;; chunk checks every array against the limit anyway.
        (when size
          (check (and (< (fourth size) arity) (>= (third size) arity)
                      (eql (fourth bound) (third size))))
          (bind (third size) :length))
        (setf limit (third bound) i (third zero))
        (check (and (if size (eql (source (fourth bound)) :length) (< (fourth bound) arity))
                    (eql (fourth zero) 0)
                    (>= limit arity) (>= i arity) (/= limit i)
                    (not (core-function-minimum core)) (not (core-function-rest-p core)))))
      (let* ((original tail) (head (take :label))
             (poll (take :poll)) (test (take :exit-ge)) flag value reads (operations 0))
        (declare (ignore poll))
        (check (and (eql (third test) i) (eql (fourth test) limit)))
        ;; Evaluate the body symbolically up to the single STORE.
        (loop for row = (car tail) for op = (second row) do
          (case op
            (:copy (copies))
            (:aref (bind (third (pop tail)) (list :element (array-input row)))
                   (push (array-input row) reads)
                   (unless flag (setf flag (third row))))
            ((:rational-product :add :sub)
             (pop tail)
             (incf operations)
             (bind (third row) (list op (source (fourth row)) (source (fifth row)))))
            (otherwise (return))))
        (let* ((store (take :store)) (out (array-input store))
               (one (take :constant)) (advance (take :add)) (jump (take :jump))
               (end (take :label))
               ;; DOTIMES without a result form stores NIL in a dead home.
               (ignored (when (eq (second (car tail)) :nil) (pop tail)))
               (ret (take :return)) (body (copy-core-function core)))
          (setf value (source (sixth store)))
          (bind (third store) :stored)
          (bind (third one) :step)
          (when ignored (check (= (length ignored) 3)) (bind (third ignored) :ignored))
          (check (and flag (eql (fourth one) 1) (eql (third advance) i)
                      (eql (fourth advance) i) (eql (fifth advance) (third one))
                      (eq (third jump) (third head)) (eq (fifth test) (third end))
                      (equal (cdr ret) (list :return out))
                      (consp value) (member (first value) '(:add :sub))))
          ;; OUT[I] = A[I] op B[I], or OUT[I] = (S * A[I]) op B[I] for a
          ;; double argument S. Either factor order is kept for NaNs.
          (destructuring-bind (kind left right) value
            (flet ((element (x) (and (consp x) (eq (first x) :element) (second x)))
                   (scalar (x) (and (integerp x) (< x arity) (/= x limit) x)))
              (check (element right))
              (let ((product (and (consp left) (eq (first left) :rational-product) left)))
                ;; Every read and operation must feed the stored value.
                ;; The packed loop would otherwise skip a signaling step.
                (check (or (element left)
                           (and product
                                (or (and (scalar (second product)) (element (third product)))
                                    (and (element (second product)) (scalar (third product)))))))
                (check (and (= operations (if product 2 1))
                            (equal (sort reads #'<)
                                   (sort (list (element right)
                                               (if product
                                                   (or (element (second product)) (element (third product)))
                                                   (element left)))
                                         #'<))))
                (dolist (row ops) (setf id (max id (first row))))
                (setf (core-function-operations body)
                      (append (ldiff ops original)
                              (list (new :label chunk) (new :poll)
                                    (if product
                                        (let ((first-scalar (scalar (second product))))
                                          (new :double-map (list kind (if first-scalar :left :right))
                                               (list flag i) out
                                               (element (if first-scalar (third product) (second product)))
                                               (element right) i limit
                                               (if first-scalar (second product) (third product))))
                                        (new :double-map kind (list flag i) out
                                             (element left) (element right) i limit))
                                    (new :branch-nil flag (third head))
                                    (new :branch-eq i limit (third end))
                                    (new :jump chunk))
                              original))
                body))))))))

(defun lower-double-reduction (core)
  (when (eq egcl.abi::*target-os* :windows) (return-from lower-double-reduction nil))
  ;; Track the current expression in each home, including packed temporaries.
  ;; Ignore copies, but reject any other writes, effects or side exits.
  (let* ((ops (core-function-operations core)) (arity (core-function-arity core))
         (h (core-function-homes core)) (tail ops) (id 0) defs)
    (unless (and (not (core-function-minimum core)) (not (core-function-rest-p core))
                 (>= arity 1) (< h egcl.abi::+home-limit+)
                 (eq (second (first ops)) :constant)
                 (eq (second (fourth ops)) :words-double))
      (return-from lower-double-reduction nil))
    (labels ((check (ok) (unless ok (return-from lower-double-reduction nil)))
             (take (op)
               (let ((row (pop tail))) (check (eq (second row) op)) row))
             (bind (dst value)
               (check (and (>= dst arity)
                           (not (member (value dst) '(:acc :limit :index :low :high)))))
               (push (cons dst value) defs)
               dst)
             (value (src) (cdr (assoc src defs)))
             (new (op &rest args) (list* (incf id) op args)))
      (let* ((low (take :constant)) (high (take :constant))
             (lo (bind (third low) :low)) (hi (bind (third high) :high))
             (poll (take :poll)) (box (take :words-double))
             (initial (bind (third box) :initial)) (copy (take :copy))
             (acc (bind (third copy) :acc)) (size (take :array-size))
             (len (bind (third size) :length)) (bound (take :copy))
             (limit (bind (third bound) :limit)) (init (take :constant))
             (i (bind (third init) :index)) (head (take :label))
             (point (take :poll)) (test (take :exit-ge))
             (chunk (gensym)) (finish (gensym)) (miss (gensym)) sources update (arithmetic 0))
        (check (and (typep (fourth low) '(unsigned-byte 32))
                    (typep (fourth high) '(unsigned-byte 32))
                    (equal (cdddr box) (list lo hi)) (eql (fourth copy) initial)
                    (< (fourth size) arity) (eql (fourth bound) len)
                    (not (member initial (list limit i)))
                    (eql (fourth init) 0) (eql (third test) i) (eql (fourth test) limit)))
        ;; Only the accumulator, limit and index enter the loop. Packed
        ;; temporaries can overwrite the initial words here. On a chunk
        ;; miss the slow path boxes those words before reusing the slots.
        (setf defs (list (cons acc :acc) (cons limit :limit) (cons i :index)))
        (loop while tail for row = (first tail) for op = (second row)
              for dst = (third row) for a = (fourth row) for b = (fifth row) do
          (case op
            (:aref (check (and (< a arity) (eql b i)))
                   (push a sources) (bind dst (list :element a)))
            (:copy (check (value a))
                   (when (eql dst acc) (setf update (value a)) (pop tail) (return))
                   (bind dst (value a)))
            ((:rational-product :add :sub)
             (incf arithmetic)
             (bind dst (list op (value a) (value b))))
            (otherwise (check nil)))
          (pop tail))
        (check (and (= arithmetic (length sources)) (member arithmetic '(1 2))
                    (consp update) (member (first update) '(:add :sub))
                    (equal (cdr update)
                           (list :acc (if (= arithmetic 1)
                                          (list :element (first sources))
                                          (list :rational-product
                                                (list :element (second sources))
                                                (list :element (first sources))))))))
        (let* ((one (take :constant)) (advance (take :add)) (back (take :jump))
               (exit (take :label))
               ;; DOTIMES without a result form stores NIL in a dead home
               ;; before the body returns the accumulator.
               (ignored (when (eq (second (car tail)) :nil) (pop tail)))
               (ret (take :return)) (body (copy-core-function core)))
          (bind (third one) :step)
          (when ignored (check (= (length ignored) 3)) (bind (third ignored) :ignored))
          ;; A resident DEFUN can retain its implicit BLOCK landing after
          ;; RETURN. Keep it on the slow path only when unreferenced.
          (when tail
            (check (and (= (length tail) 2) (eq (second (car tail)) :label)
                        (equal (cdadr tail) '(:return-saved))
                        (not (loop for row in ops until (eq row (car tail))
                                   thereis (member (third (car tail)) (cddr row)))))))
          (check (and (eql (fourth one) 1)
                      (eql (third advance) i) (eql (fourth advance) i)
                      (eql (fifth advance) (third one)) (eq (third back) (third head))
                      (eq (third exit) (fifth test)) (equal (cddr ret) (list acc))))
          (dolist (row ops) (setf id (max id (first row))))
          (setf (core-function-homes body) (1+ h)
                (core-function-operations body)
                (append
                 (list low high poll size bound init (new :label chunk) (new :poll)
                       (apply #'new :double-reduce (first update) (list h i lo hi)
                              (car (last sources)) i limit lo hi
                              (when (second sources) (list (first sources))))
                       (new :branch-nil h miss) (new :branch-eq i limit finish)
                       (new :jump chunk) (new :label finish)
                       (new :words-double acc lo hi) (new :return acc)
                       (new :label miss) box copy head point test)
                 (cdr (member test ops))))
          body)))))

(defun emit-core-t1 (core id revision &optional local-rest packed-loop-encoder roots)
  ;; Every T1 emission fits the native frame, whichever path built CORE
  ;; (a FASL relinking its structures calls here directly).
  (fit-home-limit core)
  (let ((egcl.abi::*profile-trip-tests* (trip-profile-sites core)))
    (egcl.abi::emit-baseline id revision (core-function-arity core)
                            (core-function-homes core) (profiled-loop-headers core)
                            (core-function-minimum core) (core-function-rest-p core)
                            nil nil nil nil nil nil nil roots nil nil
                            (and local-rest (core-function-stack-rest-site core))
                            nil nil nil t nil (image-accessor-guard core) nil packed-loop-encoder
                            (when (and (eq egcl.abi::*machine-target* :x64) (not roots)
                                       (not (and local-rest (core-function-stack-rest-site core))))
                              (frame-replacing-calls core (core-function-operations core))))))

(defun forward-block-copies (core)
  ;; A lexical read can snapshot a value before evaluating later
  ;; arguments. Forward a single-definition copy only when all reads
  ;; stay in its single-entry region and see an unchanged source.
  ;; DEFINED records the last write, or zero for a preexisting home.
  (let* ((count (core-function-homes core))
         (ops (core-function-operations core))
         (origin (make-array count :initial-element nil))
         (defined (make-array count :initial-element nil))
         (region 0) (order 0))
    (dotimes (i (min count (1+ (core-function-arity core))))
      (setf (aref defined i) 0))
    (dolist (fact (core-function-types core))
      (setf (aref defined (car fact)) 0))
    (loop for ins in ops for (nil kind . args) = ins do
      (incf order)
      (when (eq kind :label) (incf region))
      (multiple-value-bind (reads dest outputs)
          (egcl.abi::decode-operands (egcl.abi::core-contract kind) args count)
        (dolist (h reads)
          (let ((info (aref origin h)))
            (unless (aref defined h) (setf (aref defined h) 0))
            (when info
              (destructuring-bind (source start block) info
                (when (or (/= region block) (> (aref defined source) start)
                          (eql source dest) (member source outputs))
                  (setf (aref origin h) nil))))))
        (when dest
          ;; Leave chains one link deep. A second copy may need its
          ;; snapshot after the original source has changed.
          (setf (aref origin dest)
                (and (eq kind :copy) (null (aref defined dest))
                     (null (aref origin (second args)))
                     (list (second args) order region))
                (aref defined dest) order))
        (dolist (h outputs)
          (setf (aref origin h) nil (aref defined h) order))))
    ;; The only definition of a forwarded home is the omitted copy,
    ;; so every remaining occurrence is an input.
    (setf (core-function-operations core)
          (loop for ins in ops
                unless (and (eq (second ins) :copy) (aref origin (third ins)))
                  collect (progn
                            (map-core-homes ins (lambda (h)
                                                  (or (first (aref origin h)) h)))
                            ins)))))

(defun sink-frame-constants (core)
  ;; A wide inlined call can keep every literal argument and its snapshot
  ;; live until the first arithmetic operation. Propagate literal copies
  ;; within one region, then delay single-use loads until their consumer.
  (let* ((n (core-function-homes core)) (ops (core-function-operations core))
         (defs (make-array n :initial-element nil))
         (uses (make-array n :initial-element nil))
         (region 0) (delayed (make-hash-table :test 'eq)))
    (dotimes (i (min n (1+ (core-function-arity core)))) (setf (aref defs i) :fixed))
    (dolist (fact (core-function-types core)) (setf (aref defs (car fact)) :fixed))
    (dolist (op ops)
      (when (eq (second op) :label) (incf region))
      (when (eq (second op) :copy)
        (let ((src (aref defs (fourth op))))
          (when (and (consp src) (= region (car src)))
            (setf (second op) (second (cdr src))
                  (cdddr op) (copy-list (cdddr (cdr src)))))))
      (multiple-value-bind (reads dst outputs)
          (egcl.abi::decode-operands (egcl.abi::core-contract (second op)) (cddr op) n)
        (dolist (h reads)
          (let ((def (aref defs h)))
            (setf (aref uses h)
                  (if (and (consp def) (= region (car def)) (not (aref uses h)))
                      op :fixed))))
        (when dst
          (setf (aref defs dst)
                (if (and (null (aref defs dst)) (member (second op) '(:constant :nil :character)))
                    (cons region op) :fixed)))
        (dolist (h outputs) (setf (aref defs h) :fixed))))
    (dotimes (h n)
      (when (and (consp (aref defs h)) (consp (aref uses h)))
        (push (cdr (aref defs h)) (gethash (aref uses h) delayed))))
    (let ((ordered nil))
      (dolist (op ops)
        (dolist (load (gethash op delayed)) (push load ordered))
        (unless (and (member (second op) '(:constant :nil :character))
                     (consp (aref defs (third op))) (consp (aref uses (third op))))
          (push op ordered)))
      (setf (core-function-operations core) (nreverse ordered)))))

(defun pack-local-homes (core &optional internal)
  ;; Packing may reuse a lexical home before the source scope ends.
  (setf (core-function-debug-locals core) nil)
  ;; Labels delimit single-entry regions. Branches can leave a region
  ;; early, but cannot bypass a definition and resume within the region.
  ;; Share only temporaries written before any read in each region that
  ;; mentions them. Such a home is dead at every label, so each region's
  ;; use is a separate value with its own slot. Keep arguments, the
  ;; environment and typed homes distinct.
  (when (> (core-function-homes core) egcl.abi::+home-limit+)
    (sink-frame-constants core))
  (let* ((n (core-function-homes core))
         (owner (make-array n :initial-element nil))
         (index (make-array n :initial-element nil))
         (last-use (make-array n :initial-element nil))
         (ops (core-function-operations core))
         (block 0) (width 0) (free nil))
    (dotimes (i (min n (1+ (core-function-arity core)))) (setf (aref owner i) :fixed))
    (dolist (type (core-function-types core)) (setf (aref owner (car type)) :fixed))
    (loop for instruction in ops for (nil op . args) = instruction
          for contract = (egcl.abi::core-contract op) do
      ;; A declaration check only branches forward within its private
      ;; diamond. Neither arm defines a value consumed outside the check.
      ;; Keep its input live through both arms, then recycle its slot.
      (when (and (eq op :label) (not (and internal (gethash (car args) internal))))
        (incf block))
      (flet ((visit (i write)
               (let ((prior (aref owner i)))
                 (cond ((eql prior block) (setf (car (aref last-use i)) instruction))
                       ((and write (not (eq prior :fixed)))
                        (setf (aref owner i) block)
                        (push instruction (aref last-use i)))
                       (t (setf (aref owner i) :fixed))))))
        (multiple-value-bind (reads dst outputs) (egcl.abi::decode-operands contract args n)
          (dolist (i reads) (visit i nil))
          (when dst (visit dst t))
          (dolist (i outputs) (visit i t)))))
    (dotimes (i n)
      (if (eq :fixed (aref owner i))
          (setf (aref index i) width width (1+ width))
          (setf (aref last-use i) (nreverse (aref last-use i)))))
    ;; Allocate on the first mention in a region. Retire a slot only after
    ;; the complete instruction, including every packet output and
    ;; repeated operand.
    (loop with prior = nil with omitted = nil
          for instruction in ops
          for retire = nil for ended = nil
          for copy = (and (eq (second instruction) :copy) (fourth instruction)) do
      (flet ((home (i)
               (let ((slot (or (aref index i)
                               (setf (aref index i) (if free (pop free) (prog1 width (incf width)))))))
                 (when (and (integerp (aref owner i)) (eq instruction (first (aref last-use i))))
                   (pop (aref last-use i))
                   (push i ended)
                   (push slot retire))
                 slot)))
        (map-core-homes instruction #'home))
      ;; An adjacent copy is the last use of this block-local value.
      ;; Redirect the producer before retiring its temporary. Keep typed
      ;; destinations separate and never introduce an input/output alias.
      ;; The operand spine was rebuilt by MAP-CORE-HOMES, so the original
      ;; producer and its operation ID remain available for recovery.
      (cond ((and copy (member copy ended)
                  (member (second prior) '(:copy :constant :literal :symbol :nil :string
                                           :add :sub :char :schar :char-code :code-char
                                           :logand :aref :svref :car :cdr :call))
                  (eql (third prior) (fourth instruction))
                  (not (member (third instruction) (cdddr prior)))
                  (not (loop for (home) in (core-function-types core)
                             thereis (eql (aref index home) (third instruction)))))
             (setf (third prior) (third instruction))
             (unless omitted (setf omitted (make-hash-table :test #'eq)))
             (setf (gethash instruction omitted) t))
            (t (setf prior instruction)))
      (dolist (i ended) (setf (aref index i) nil))
      (setf free (nconc retire free))
      finally (when omitted
                (setf (core-function-operations core)
                      (loop for op in ops unless (gethash op omitted) collect op))))
    ;; Fixed slots remain distinct but may move past packed temporaries.
    (setf (core-function-types core)
          (loop for (i . spec) in (core-function-types core)
                collect (cons (aref index i) spec))
          (core-function-homes core) width)))

;;; A body whose frame still exceeds the native home limit after
;;; PACK-LOCAL-HOMES (a macro that copies a body per case can leave
;;; thousands of values live across labels) shares homes by liveness.
;;; Blocks split at labels and after control operations. A block's
;;; successors are its fall-through, every label its operations name, and
;;; every landing pad, since any call can unwind to one. Two homes may
;;; share a slot unless one is written while the other is live after the
;;; write, or both are operands of one instruction. Arguments, the
;;; environment, typed homes and any home live on entry keep their own.
(defun pack-homes-by-liveness (core)
  (let* ((n (core-function-homes core))
         (ops (coerce (core-function-operations core) 'simple-vector))
         (count (length ops))
         (labels (make-hash-table :test 'eql))
         (landings nil)
         (reads (make-array count)) (writes (make-array count))
         (read-list (make-array count)) (write-list (make-array count))
         (targets (make-array count :initial-element nil))
         (control (make-array count :initial-element nil))
         (fixed (make-array n :initial-element nil))
         (mentioned (make-array n :initial-element nil)))
    (dotimes (i (min n (1+ (core-function-arity core)))) (setf (aref fixed i) t))
    (dolist (type (core-function-types core)) (setf (aref fixed (car type)) t))
    (loop for instruction across ops for i from 0
          when (eq (second instruction) :label)
            do (setf (gethash (third instruction) labels) i))
    (labels ((named-labels (x)
               (cond ((and (or (symbolp x) (integerp x)) (gethash x labels)) (list x))
                     ((consp x) (append (named-labels (car x)) (named-labels (cdr x))))))
             (bits (homes) (let ((m 0)) (dolist (h homes m) (setf m (logior m (ash 1 h)))))))
      (loop for instruction across ops for i from 0
            for (nil op . args) = instruction
            for contract = (egcl.abi::core-contract op) do
        (multiple-value-bind (r dst outputs) (egcl.abi::decode-operands contract args n)
          (let ((w (if dst (cons dst outputs) outputs)))
            (dolist (h (append r w)) (setf (aref mentioned h) t))
            (setf (aref reads i) (bits r) (aref writes i) (bits w)
                  (aref read-list i) r (aref write-list i) w)))
        (unless (eq op :label)
          (setf (aref targets i) (named-labels args))
          (when (member op '(:push-block :push-catch :push-cleanup :push-tags))
            (setf landings (union landings (aref targets i)))))
        (setf (aref control i) (egcl.abi::core-contract-control contract)))
      ;; Blocks: [start, end] index pairs.
      (let* ((starts (loop for i below count
                           when (or (zerop i) (eq (second (aref ops i)) :label)
                                    (member (aref control (1- i)) '(:jump :return :transfer :eq :nil :exit :miss)))
                             collect i))
             (nb (length starts))
             (block-start (coerce starts 'simple-vector))
             (block-of-label (make-hash-table :test 'eql))
             (succ (make-array nb :initial-element nil))
             (use (make-array nb :initial-element 0)) (def (make-array nb :initial-element 0))
             (live-in (make-array nb :initial-element 0)) (live-out (make-array nb :initial-element 0)))
        (flet ((block-end (b) (if (< (1+ b) nb) (1- (aref block-start (1+ b))) (1- count))))
          (dotimes (b nb)
            (let ((first (aref block-start b)))
              (when (eq (second (aref ops first)) :label)
                (setf (gethash (third (aref ops first)) block-of-label) b))))
          (dotimes (b nb)
            (let* ((end (block-end b)) (u 0) (d 0) (names nil))
              (loop for i from (aref block-start b) to end do
                (setf u (logior u (logandc2 (aref reads i) d))
                      d (logior d (aref writes i))
                      names (append (aref targets i) names)))
              (setf (aref use b) u (aref def b) d)
              (setf (aref succ b)
                    (remove-duplicates
                     (append (unless (or (= b (1- nb))
                                         (member (aref control end) '(:jump :return :transfer)))
                               (list (1+ b)))
                             (loop for name in (append names landings)
                                   for target = (gethash name block-of-label)
                                   when target collect target))))))
          (loop for changed = nil do
            (loop for b from (1- nb) downto 0 do
              (let* ((out (let ((m 0)) (dolist (s (aref succ b) m) (setf m (logior m (aref live-in s))))))
                     (in (logior (aref use b) (logandc2 out (aref def b)))))
                (unless (and (= out (aref live-out b)) (= in (aref live-in b)))
                  (setf (aref live-out b) out (aref live-in b) in changed t))))
                while changed)
          ;; Homes live on entry read their initial frame contents.
          (when (plusp nb)
            (dotimes (h n) (when (logbitp h (aref live-in 0)) (setf (aref fixed h) t))))
          (let ((interference (make-array n :initial-element 0)))
            (dotimes (b nb)
              (let ((live (aref live-out b)))
                (loop for i from (block-end b) downto (aref block-start b) do
                  (let* ((w (aref writes i)) (r (aref reads i)) (both (logior w r)))
                    (dolist (h (aref write-list i))
                      (setf (aref interference h) (logior (aref interference h) live both)))
                    (dolist (h (aref read-list i))
                      (setf (aref interference h) (logior (aref interference h) both)))
                    (setf live (logior (logandc2 live w) r))))))
            ;; Make the relation symmetric.
            (dotimes (h n)
              (dotimes (j n)
                (when (logbitp j (aref interference h))
                  (setf (aref interference j) (logior (aref interference j) (ash 1 h))))))
            (let ((index (make-array n :initial-element nil)) (width 0))
              (dotimes (h n)
                (when (or (aref fixed h) (not (aref mentioned h)))
                  (setf (aref index h) width width (1+ width))))
              (let ((base width))
                (dotimes (h n)
                  (unless (aref index h)
                    (let ((taken nil))
                      (dotimes (j n)
                        (when (and (logbitp j (aref interference h)) (aref index j) (>= (aref index j) base))
                          (push (aref index j) taken)))
                      (let ((slot (loop for c from base unless (member c taken) return c)))
                        (setf (aref index h) slot width (max width (1+ slot))))))))
              (loop for instruction across ops
                    do (map-core-homes instruction (lambda (i) (aref index i))))
              (setf (core-function-types core)
                    (loop for (i . spec) in (core-function-types core)
                          collect (cons (aref index i) spec))
                    (core-function-homes core) width))))))))

(defun fit-home-limit (core)
  ;; Region packing first; liveness only when the frame still overflows.
  (when (> (core-function-homes core) egcl.abi::+home-limit+)
    (pack-local-homes core))
  (when (> (core-function-homes core) egcl.abi::+home-limit+)
    (pack-homes-by-liveness core)))

(defun emit-seed (core id revision &optional root-planner)
  (forward-result-calls core)
  (fit-home-limit core)
  (emit-core-t1 core id revision (not egcl.abi::*profile-t1*) nil
                (and root-planner (funcall root-planner core))))

(defun compile-seed (s definition slots id revision)
  (let ((core (lower-seed s definition slots)))
    (link-structures s (vector core))
    (emit-seed core id revision)))

(defun compile-seed-file (session stream slots)
  "Lower each load definition in its own compile-time environment.
Only return the collected code objects if the complete source succeeds."
  (let ((cores (make-array 8 :adjustable t :fill-pointer 0)) (ids nil))
    (assert (not (session-on-action session)))
    (unwind-protect
         (progn
           (setf (session-on-action session)
                 (lambda (form id)
                   (unless (member (car form)
                                   (cons (cltl2-name session "DEFINE-DECLARATION")
                                         (mapcar (lambda (name) (standard-name session name))
                                                 '("DEFPACKAGE" "IN-PACKAGE" "DEFCONSTANT"
                                                   "DECLAIM"))))
                     (push id ids)
                     (vector-push-extend (lower-seed session form slots) cores))))
           (process-source session stream)
           (link-structures session cores)
           (loop for core across cores for id in (nreverse ids)
                 collect (cons (core-function-name core) (emit-seed core id 1))))
      (setf (session-on-action session) nil))))

(defun compile-seed-library (session stream)
  ;; Permit only these definitions to extend target COMMON-LISP, and only
  ;; while compiling the trusted seed library. All ordinary users are denied.
  (unwind-protect
       (progn
         (setf (session-seed-definitions session)
               (mapcar (lambda (name) (standard-name session name))
                       '("WHEN" "UNLESS")))
         (compile-seed-file session stream nil))
    (setf (session-seed-definitions session) nil)))
