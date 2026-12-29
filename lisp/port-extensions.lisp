;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :egcl-ports (:use :cl))
(in-package :egcl-ports)

;;; Compare-and-swap. CAR, CDR, FIRST, REST, SVREF, a writable tagged
;;; DEFSTRUCT slot accessor and SLOT-VALUE of a standard instance or
;;; class-allocated slot use a hardware compare-exchange on the field,
;;; atomic even against plain stores from other threads, and return the
;;; value observed: the swap happened exactly when it is EQ to OLD. Place
;;; subforms, OLD and NEW are each evaluated once, in that order. Other
;;; places, and SLOT-VALUE of objects without ordinary slot storage,
;;; serialize through one lock, which is not atomic against plain stores.
(defvar *cas-lock* (egcl-thread:make-mutex :name "CAS" :recursive t))

(defun resident-structure-slot (accessor)
  ;; The slot plan for a structure ACCESSOR the resident compiler has
  ;; registered, its layout's name and the layout's plan, or NIL. A child
  ;; whose :CONC-NAME repeats an inherited accessor defers to its parent.
  (let* ((xc (find-package "EGCL.XC"))
         (variable (and xc (find-symbol "*RESIDENT-SESSION*" xc)))
         (layouts (and xc (find-symbol "SESSION-LAYOUTS" xc)))
         (session (and variable (boundp variable) (symbol-value variable)))
         (table (and session layouts (fboundp layouts) (funcall layouts session)))
         (best nil) (depth nil))
    (when (hash-table-p table)
      (maphash (lambda (name plan)
                 (unless (getf plan :storage)
                   (let ((slot (find accessor (getf plan :slots) :key (lambda (s) (getf s :accessor))))
                         (d (loop for p = plan then (gethash (getf p :parent) table)
                                  while p count t)))
                     (when (and slot (or (null depth) (< d depth)))
                       (setf best (list slot name plan) depth d)))))
               table))
    (values-list best)))

(defun double-slot-p (slot)
  ;; Double slots always use the locking fallback for atomic operations.
  (let ((type (getf slot :type)))
    (and (symbolp type) (string= (symbol-name type) "DOUBLE-FLOAT"))))

(defun structure-field (accessor)
  ;; (LAYOUT INDEX TYPE) for a tagged writable slot read by ACCESSOR, or NIL.
  ;; Only x86-64 moves double slots to a raw suffix (see VARIANT).
  (multiple-value-bind (slot layout plan) (resident-structure-slot accessor)
    (when (and slot (not (getf slot :read-only)) (not (double-slot-p slot)))
      (let* ((index (getf slot :index))
             (raw #-x86-64 0
                  #+x86-64 (count-if (lambda (s)
                                       (and (< (getf s :index) index) (double-slot-p s)))
                                     (getf plan :slots))))
        (list layout (- index raw) (getf slot :type))))))

(defun structure-type-error (object layout)
  (error 'type-error :datum object :expected-type layout))

(defun slot-type-error (value type)
  (error 'type-error :datum value :expected-type type))

(defvar *slot-probe* (make-symbol "PROBE"))

(defun slot-index (fields name)
  (loop for i from 0 below (1- (length fields)) by 2
        when (eq (svref fields i) name) return (1+ i)))

(defun slot-vector (object name)
  ;; The simple vector holding bound slot NAME of an ordinary standard
  ;; instance, alternating names and values, or NIL. Instance slots are
  ;; in the instance's field 1; a class slot's location is its own cell.
  (let ((class (class-of object)))
    (when (and (eq (class-of class) (find-class 'standard-class))
               (not (typep object '(or class condition function)))
               (slot-boundp object name))
      (let ((slot (find name (egcl-mop:class-slots class) :key #'egcl-mop:slot-definition-name)))
        (when slot
          (let* ((location (egcl-mop:slot-definition-location slot))
                 (fields (if (simple-vector-p location)
                             location
                             (egcl-prim:atomic-operation 2 object 1 *slot-probe* *slot-probe*))))
            (and (simple-vector-p fields) (slot-index fields name) fields)))))))

(defun locked-slot-cas (object name old new)
  (egcl-thread:with-mutex (*cas-lock*)
    (let ((actual (slot-value object name)))
      (when (eq actual old) (setf (slot-value object name) new))
      actual)))

(defun atomic-place (place env)
  ;; (BINDINGS READER SWAP) for a place with a hardware compare-exchange,
  ;; or NIL. BINDINGS evaluate the place's subforms in order. SWAP maps
  ;; forms for the old and new values to a form returning the observed one.
  (declare (ignore env))
  (when (consp place)
    (let ((o (gensym "OBJECT")) (i (gensym "INDEX")))
      (flet ((field (kind reader &optional index)
               (list (list* (list o (second place)) (and index (list (list i index))))
                     reader
                     (lambda (old new)
                       `(egcl-prim:atomic-operation ,kind ,o ,(if index i 0) ,old ,new)))))
        (case (car place)
          ((car first) (and (= (length place) 2) (field 0 `(car ,o))))
          ((cdr rest) (and (= (length place) 2) (field 1 `(cdr ,o))))
          (svref (and (= (length place) 3) (field 2 `(svref ,o ,i) (third place))))
          (slot-value
           (when (= (length place) 3)
             (let ((n (gensym "NAME")) (v (gensym "FIELDS")) (j (gensym "INDEX")))
               (list `((,o ,(second place)) (,n ,(third place))
                       (,v (slot-vector ,o ,n)) (,j (and ,v (slot-index ,v ,n))))
                     `(if ,v (svref ,v ,j) (slot-value ,o ,n))
                     (lambda (old new)
                       `(if ,v
                            (egcl-prim:atomic-operation 2 ,v ,j ,old ,new)
                            (locked-slot-cas ,o ,n ,old ,new)))))))
          (t
           (let ((field (and (symbolp (car place)) (= (length place) 2)
                             (structure-field (car place)))))
             (when field
               (destructuring-bind (layout index type) field
                 (list `((,o (let ((,o ,(second place)))
                               (if (typep ,o ',layout) ,o (structure-type-error ,o ',layout)))))
                       `(,(car place) ,o)
                       (lambda (old new)
                         (let ((store (if (eq type t)
                                          new
                                          (let ((value (gensym "VALUE")))
                                            `(let ((,value ,new))
                                               (if (typep ,value ',type) ,value (slot-type-error ,value ',type)))))))
                           `(egcl-prim:atomic-operation 2 ,o ,index ,old ,store)))))))))))))

(defmacro cas (place old new &environment env)
  (let ((atomic (atomic-place place env)))
    (if atomic
        (destructuring-bind (bindings reader swap) atomic
          (declare (ignore reader))
          (let ((expected (gensym)) (desired (gensym)))
            `(let* (,@bindings (,expected ,old) (,desired ,new))
               ,(funcall swap expected desired))))
        (multiple-value-bind (temps values stores writer reader)
            (get-setf-expansion place env)
          (unless (= (length stores) 1)
            (error "CAS requires a single-valued place: ~S" place))
          (let ((expected (gensym)) (actual (gensym)))
            `(let* (,@(mapcar #'list temps values)
                    (,expected ,old)
                    (,(car stores) ,new))
               (egcl-thread:with-mutex (*cas-lock*)
                 (let ((,actual ,reader))
                   (when (eq ,expected ,actual) ,writer)
                   ,actual))))))))

(defmacro atomic-update (place delta operator &environment env)
  ;; Retry a compare-exchange until it installs OPERATOR applied to the
  ;; value it read. Return the previous value, as SB-EXT:ATOMIC-INCF.
  ;; Other places update under the CAS lock.
  (let ((atomic (atomic-place place env)) (d (gensym "DELTA")) (old (gensym "OLD")))
    (if atomic
        (destructuring-bind (bindings reader swap) atomic
          `(let* (,@bindings (,d ,delta))
             (loop
               (let ((,old ,reader))
                 (when (eq ,old ,(funcall swap old `(,operator ,old ,d)))
                   (return ,old))))))
        (multiple-value-bind (temps values stores writer reader)
            (get-setf-expansion place env)
          (unless (= (length stores) 1)
            (error "Atomic update requires a single-valued place: ~S" place))
          `(let* (,@(mapcar #'list temps values) (,d ,delta))
             (egcl-thread:with-mutex (*cas-lock*)
               (let* ((,old ,reader) (,(car stores) (,operator ,old ,d)))
                 ,writer
                 ,old)))))))

(defmacro atomic-incf (place &optional (delta 1))
  `(atomic-update ,place ,delta +))

(defmacro atomic-decf (place &optional (delta 1))
  `(atomic-update ,place ,delta -))

(defun ascii-format-p (format)
  (let ((name (and (symbolp format) (symbol-name format))))
    (cond ((member name '("UTF-8" "UTF8" "DEFAULT") :test #'equal) nil)
          ((member name '("ASCII" "US-ASCII") :test #'equal) t)
          (t (error "Unsupported external format ~S" format)))))

(defun codec-end (source start end)
  (let ((limit (or end (length source))))
    (unless (and (integerp start) (integerp limit) (<= 0 start limit (length source)))
      (error "Invalid text conversion range ~S to ~S" start end))
    limit))

(defun string-to-octets (string &key (external-format :utf-8) (start 0) end null-terminate)
  (check-type string string)
  (let ((ascii (ascii-format-p external-format))
        (limit (codec-end string start end))
        (size (if null-terminate 1 0)))
    (loop for i from start below limit for n = (char-code (char string i)) do
      (incf size (cond ((< n 128) 1)
                       (ascii (error "Cannot encode ~S as ASCII" (char string i)))
                       ((< n 2048) 2) ((< n 65536) 3) (t 4))))
    (let ((out (make-array size :element-type '(unsigned-byte 8))) (at 0))
      (flet ((put (byte) (setf (aref out at) byte) (incf at)))
        (loop for i from start below limit for n = (char-code (char string i)) do
          (cond ((< n 128) (put n))
                ((< n 2048) (put (+ 192 (ash n -6))))
                ((< n 65536) (put (+ 224 (ash n -12))))
                (t (put (+ 240 (ash n -18))) (put (+ 128 (ldb (byte 6 12) n)))))
          (when (>= n 2048) (put (+ 128 (ldb (byte 6 6) n))))
          (when (>= n 128) (put (+ 128 (logand n 63)))))
        (when null-terminate (put 0)))
      out)))

(defun read-octet (vector index)
  (let ((byte (aref vector index)))
    (check-type byte (unsigned-byte 8))
    byte))

(defun octets-to-string (vector &key (external-format :utf-8) (start 0) end)
  (check-type vector vector)
  (let* ((ascii (ascii-format-p external-format))
         (limit (codec-end vector start end))
         (out (make-string (- limit start))) (at 0) (i start))
    ;; Consume the longest valid prefix on malformed input. The first
    ;; offending byte starts the next character, as in Evergreen.
    (loop while (< i limit) do
      (let* ((lead (read-octet vector i))
             (count (cond ((< lead 128) 0) (ascii -1)
                          ((<= 194 lead 223) 1) ((<= 224 lead 239) 2)
                          ((<= 240 lead 244) 3) (t -1)))
             (code (case count (0 lead) (1 (logand lead 31))
                         (2 (logand lead 15)) (3 (logand lead 7)) (t #xfffd))))
        (incf i)
        (dotimes (j count)
          (let ((b (and (< i limit) (read-octet vector i))))
            (unless (and b (<= 128 b 191)
                         (or (plusp j)
                             (case lead (224 (>= b 160)) (237 (< b 160))
                                   (240 (>= b 144)) (244 (< b 144)) (t t))))
              (setq code #xfffd)
              (return))
            (setq code (+ (ash code 6) (- b 128)))
            (incf i)))
        (setf (char out at) (code-char code))
        (incf at)))
    (if (= at (length out)) out (subseq out 0 at))))

(defun packed-octets (sequence)
  (if (typep sequence '(simple-array (unsigned-byte 8) (*)))
      sequence
      (coerce sequence '(simple-array (unsigned-byte 8) (*)))))

(defun inflate (sequence &optional (format :deflate))
  (let* ((name (and (symbolp format) (symbol-name format)))
         (mode (position name '("DEFLATE" "ZLIB" "GZIP") :test #'equal)))
    (unless mode
      (error 'type-error :datum format :expected-type '(member :deflate :zlib :gzip)))
    (or (egcl-prim:inflate (packed-octets sequence) mode)
        (error 'stream-error :stream nil))))

(import '(cas atomic-incf atomic-decf string-to-octets octets-to-string inflate) :egcl-ext)
(export '(cas atomic-incf atomic-decf string-to-octets octets-to-string inflate) :egcl-ext)
;;; Ironclad owns the state vectors. These operations update them in
;;; place and return NIL. The numeric selectors match code/crypto.rs.
(defmacro define-block-operation (name mode &rest args)
  ;; Signal a catchable PROGRAM-ERROR for missing or extra arguments
  ;; even on callers whose fixed-arity ABI check would terminate the call.
  `(defun ,name (&optional ,@(loop for arg in args collect
                                  `(,arg (error 'program-error))) &rest extra)
     (when extra (error 'program-error))
     (unless (egcl-prim:crypto-block ,mode ,@args)
       (error 'simple-type-error :datum :redacted :expected-type nil
              :format-control "Invalid arguments to ~S" :format-arguments (list ',name)))
     nil))

(define-block-operation crypto-aes-encrypt-block 0 keys rounds src start dst offset)
(define-block-operation crypto-aes-decrypt-block 1 keys rounds src start dst offset)
(define-block-operation crypto-ghash-mul 2 accumulator key)
(define-block-operation crypto-sha256-block 3 state data start)
(define-block-operation crypto-sha256-words 4 state words)
(define-block-operation crypto-sha512-block 5 state data start)
(define-block-operation crypto-sha512-words 6 state words)
(define-block-operation crypto-keccak-f1600 7 state)
(define-block-operation crypto-keccak-absorb 8 state rate data start)

(let ((names '(crypto-aes-encrypt-block
               crypto-aes-decrypt-block
               crypto-ghash-mul
               crypto-sha256-block
               crypto-sha256-words
               crypto-sha512-block
               crypto-sha512-words
               crypto-keccak-f1600
               crypto-keccak-absorb)))
  (import names :egcl-ext)
  (export names :egcl-ext))
(in-package :cl-user)

;;; The old Evergreen's DEFTYPE registry, which ports read as
;;; CL::*TYPE-EXPANDERS*. Each
;;; run-time DEFTYPE adds (NAME EXPANDER); see %REGISTER-TYPE-EXPANDER.
(defvar egcl-mop::*type-expanders* nil)

;;; Only the token and callback are strong. The collector updates the token's
;;; association after moving live objects and discards it before address reuse.
(defvar *finalizers* nil)
;; Weak tokens are process-local. Restoring an image must not run stale callbacks.
(push (lambda () (setq *finalizers* nil)) egcl-ext:*init-hooks*)
(defvar *finalizer-lock* (egcl-thread:make-mutex :name "Finalizers" :recursive t))

(defun finalize (object function &key dont-save)
  (declare (ignore dont-save))
  (unless (functionp function)
    (error 'type-error :datum function :expected-type 'function))
  (let ((token (egcl-prim:weak-reference (cons nil nil) object)))
    (unless token (error 'type-error :datum object :expected-type '(or cons array standard-object)))
    (egcl-thread:with-mutex (*finalizer-lock*)
      (push (cons token function) *finalizers*)))
  object)

(defun cancel-finalization (object)
  (egcl-thread:with-mutex (*finalizer-lock*)
    (when object
      (setf *finalizers*
            (delete-if (lambda (entry)
                         (eq object (egcl-prim:weak-reference (car entry))))
                       *finalizers*))))
  nil)

(defun gc (&key full verbose)
  (declare (ignore verbose))
  (egcl-prim:request-gc full)
  ;; Detach first. A callback may register a new finalizer or collect again.
  (let ((pending nil) (live nil))
    (egcl-thread:with-mutex (*finalizer-lock*)
      (dolist (entry *finalizers*)
        (if (egcl-prim:weak-reference (car entry))
            (push entry live)
            (push (cdr entry) pending)))
      (setf *finalizers* (nreverse live)))
    (dolist (callback pending) (ignore-errors (funcall callback))))
  nil)

(import '(gc finalize cancel-finalization) :egcl-ext)
(export '(gc finalize cancel-finalization) :egcl-ext)

(defun get-precise-time ()
  ;; Split one wall-clock sample so the fields cannot straddle a second.
  (multiple-value-bind (seconds fraction) (floor (egcl-prim:clock 7) 1000000000)
    (values (+ seconds 2208988800) fraction)))

(defun real-time-nanoseconds () (egcl-prim:clock 8))

(import '(get-precise-time real-time-nanoseconds) :egcl-ext)
(export '(get-precise-time real-time-nanoseconds) :egcl-ext)

;;; Cryptographically strong bytes from the operating system.
(defun fill-random-bytes (vector &key (start 0) end)
  "Fill VECTOR, an (UNSIGNED-BYTE 8) vector, from START to END with OS random bytes. Return VECTOR."
  (check-type vector (vector (unsigned-byte 8)))
  (let ((end (or end (length vector))))
    (check-type start (integer 0))
    (check-type end (integer 0))
    (unless (<= start end (length vector))
      (error "Bounds ~D and ~D are invalid for a vector of length ~D" start end (length vector)))
    ;; The runtime (code/crypto.rs, selector 9) fills simple octet vectors.
    (flet ((fill (octets start end)
             (unless (egcl-prim:crypto-block 9 octets start end)
               (error "Could not read OS random bytes"))
             octets))
      (if (typep vector '(simple-array (unsigned-byte 8) (*)))
          (fill vector start end)
          (replace vector (fill (make-array (- end start) :element-type '(unsigned-byte 8)) 0 (- end start))
                   :start1 start)))
    vector))

(defun os-random-bytes (count)
  "Return a fresh (UNSIGNED-BYTE 8) vector of COUNT OS random bytes."
  (check-type count (integer 0))
  (fill-random-bytes (make-array count :element-type '(unsigned-byte 8))))

(import '(fill-random-bytes os-random-bytes) :egcl-ext)
(export '(fill-random-bytes os-random-bytes) :egcl-ext)

;;; The external format :DEFAULT means for character files: :UTF-8, or
;;; :LATIN-1 for one octet per character, as SB-IMPL::*DEFAULT-EXTERNAL-FORMAT*.
(defvar egcl-ext:*default-external-format* :utf-8)

;;; Package locks, as SB-EXT names them. COMMON-LISP is the one locked
;;; package. While *IGNORE-PACKAGE-LOCKS* is true, code may define,
;;; assign or bind its names. At top level, the compiler also ignores the
;;; lock while it compiles the body of either macro, so a DEFUN inside
;;; one may redefine a COMMON-LISP function. Elsewhere, a definition of a
;;; COMMON-LISP name checks the flag when it runs. Once redefined, a
;;; standard function is called through its symbol.
(defvar egcl-ext:*ignore-package-locks* nil)

(defun unlocks-common-lisp-p (packages)
  (some (lambda (designator)
          (eq (if (packagep designator) designator (find-package designator))
              (find-package "COMMON-LISP")))
        packages))

(defmacro egcl-ext:without-package-locks (&body body)
  `(let ((egcl-ext:*ignore-package-locks* t)) ,@body))

(defmacro egcl-ext:with-unlocked-packages ((&rest packages) &body body)
  `(let ((egcl-ext:*ignore-package-locks*
           (or egcl-ext:*ignore-package-locks* (unlocks-common-lisp-p ',packages))))
     ,@body))

;;; Called with the condition and itself by INVOKE-DEBUGGER, BREAK and
;;; unhandled errors before *DEBUGGER-HOOK*, bound to NIL meanwhile, as
;;; SB-EXT:*INVOKE-DEBUGGER-HOOK*. Swank installs its debugger here.
(defvar egcl-ext:*invoke-debugger-hook* nil)

;;; REPL colour. :AUTO colours when *ERROR-OUTPUT*'s descriptor is a
;;; terminal, unless --no-color is given, NO_COLOR is set and non-empty
;;; (no-color.org) or TERM is dumb or unset; FORCE_COLOR or CLICOLOR_FORCE
;;; colours off a terminal too. Only the 16 ANSI colours and bold, which
;;; the terminal's theme maps, so they suit light and dark backgrounds.
(defvar egcl-ext::*repl-color* :auto
  "Colour the REPL's prompts, errors, warnings and debugger: T, NIL or :AUTO.")
(export 'egcl-ext::*repl-color* :egcl-ext)

(defun egcl-ext::%repl-color-p ()
  (flet ((set-p (name)
           (let ((value (egcl-ext:getenv name)))
             (and value (plusp (length value)) (string/= value "0")))))
    (case egcl-ext::*repl-color*
      ((nil) nil)
      (:auto
       (let ((args (cdr (egcl-ext:raw-command-line-arguments))))
         (cond ((member "--no-color" (ldiff args (member "--" args :test #'equal)) :test #'equal) nil)
               ((let ((no (egcl-ext:getenv "NO_COLOR"))) (and no (plusp (length no)))) nil)
               ((or (set-p "FORCE_COLOR") (set-p "CLICOLOR_FORCE")) t)
               ((member (egcl-ext:getenv "TERM") '(nil "" "dumb") :test #'equal) nil)
               (t (ignore-errors (egcl-terminal:terminal-p 2))))))
      (t t))))

(defun egcl-ext::%repl-paint (style text)
  "TEXT in STYLE when the REPL colours, else TEXT itself."
  (let ((code (case style
                (:prompt "1;32") (:error "31") (:alarm "1;31") (:warning "33")
                (:heading "1") (:number "36") (:dim "2"))))
    (if (and code (egcl-ext::%repl-color-p))
        (format nil "~C[~Am~A~C[0m" (code-char 27) code text (code-char 27))
        text)))

(in-package :egcl-ports)

(defvar *loop-final-index* :exhausted
  "At LOOP expansion time, choose the value left by a bounded arithmetic
driver on exhaustion. :EXHAUSTED leaves the first value outside the bound.
:LAST keeps the last in-range value, or the initial value for an empty range.")

(import '(*loop-final-index*) :egcl-ext)
(export '(*loop-final-index*) :egcl-ext)

;;; Definitions. The compiler notes each DEFUN, DEFMACRO, DEFGENERIC,
;;; DEFMETHOD, DEFVAR, DEFPARAMETER, DEFCONSTANT, DEFCLASS, DEFSTRUCT,
;;; DEFINE-CONDITION, DEFTYPE, DEFINE-COMPILER-MACRO, DEFSETF,
;;; DEFINE-SETF-EXPANDER, DEFINE-MODIFY-MACRO, DEFINE-METHOD-COMBINATION,
;;; DEFINE-SYMBOL-MACRO and DEFPACKAGE it processes from source LOAD,
;;; EVAL or the REPL at once, and COMPILE-FILE's from a load action at
;;; the end of the FASL (compiler/bootstrap/expand.lisp). A note keeps the
;;; lambda list as written, and the file, the character offset of the
;;; top-level form and the form path when source tracking is on.

(defvar *source-tracking-policy* t
  "When definitions record their source location: T always, NIL never,
or (DEBUG n) when the DEBUG quality in effect is at least n. Lambda lists
are recorded regardless. Bind it to NIL before building an image that
should not carry pathnames.")

(defvar *source-file* nil
  "The file EVAL attributes definitions to, a pathname or namestring, or NIL.")

(defvar *source-position* nil
  "The character offset in *SOURCE-FILE* EVAL attributes definitions to.")

;;; (KIND . NAME) => #(LAMBDA-LIST FILE OFFSET PATH)
(defvar *definitions* (make-hash-table :test 'equal :synchronized t))

(defun forget-loaded-core (function)
  ;; A DEBUG 2 function keeps its arguments: give the optimizer no Core
  ;; to inline it into callers or promote it to T2 from.
  (let* ((xc (find-package "EGCL.XC"))
         (table (and xc (find-symbol "*LOADED-CORE*" xc))))
    (when (and table (boundp table) (hash-table-p (symbol-value table)) (functionp function))
      (remhash function (symbol-value table)))))

(defun %note-definitions (notes)
  (dolist (note notes)
    (destructuring-bind (kind name lambda-list file offset path &optional debugp) note
      (setf (gethash (cons kind name) *definitions*) (vector lambda-list file offset path))
      (when (and debugp (eq kind :function) (fboundp name))
        (forget-loaded-core (fdefinition name))))))

(defun clear-definition-sources ()
  "Forget every recorded source location, keeping lambda lists."
  (maphash (lambda (key entry)
             (declare (ignore key))
             (setf (svref entry 1) nil (svref entry 2) nil (svref entry 3) nil))
           *definitions*)
  (values))

(defun definition-entry (kind name)
  (gethash (cons kind name) *definitions*))

(defun lambda-list-arity (list)
  ;; (REQUIRED . MAXIMUM) as EXPLAIN-OPTIMIZATION reports it.
  (let ((required 0) (optional 0) (state :required))
    (dolist (p list (cons required (+ required optional)))
      (case p
        (&optional (setf state :optional))
        ((&rest &body &key) (return (cons required nil)))
        (&aux (return (cons required (+ required optional))))
        (&allow-other-keys)
        (t (if (eq state :required) (incf required) (incf optional)))))))

(defun ordinary-lambda-list (name function)
  ;; The recorded lambda list of the DEFUN that made FUNCTION, if FUNCTION
  ;; is still NAME's definition and takes the arguments it says.
  (let ((entry (definition-entry :function name)))
    (when (and entry (listp (svref entry 0))
               (ignore-errors (eq (fdefinition name) function)))
      (let ((arity (getf (egcl-ext:explain-optimization function) :arity))
            (list (svref entry 0)))
        (when (or (null arity) (equal arity (lambda-list-arity list))
                  (and (null (cdr arity)) (null (cdr (lambda-list-arity list)))
                       (eql (car arity) (car (lambda-list-arity list)))))
          (values list t))))))

(defun macro-definition (symbol)
  ;; MACRO-FUNCTION, which code built with the image cannot call directly.
  (let ((reader (find-symbol "READ-MACRO-FUNCTION" "EGCL.XC")))
    (and reader (fboundp reader) (funcall reader symbol))))

(defun function-lambda-list (function)
  "The lambda list of FUNCTION, a function or function name, and T, or NIL
and NIL when unknown. DEFUN, DEFMACRO and DEFGENERIC record theirs. Other
native code keeps only its argument counts, so its list names parameters
by position: (ARG0 ARG1 &OPTIONAL ARG2 &REST MORE)."
  (let* ((name (if (functionp function) (nth-value 2 (function-lambda-expression function)) function))
         (macro (and (symbolp function) (not (special-operator-p function)) (macro-definition function)))
         (f (cond ((functionp function) function)
                  (macro nil)
                  ;; FDEFINITION of a macro or special operator signals.
                  ((and (or (symbolp function) (consp function)) (fboundp function))
                   (handler-case (fdefinition function) (error () nil))))))
    (cond (macro
           (let ((entry (definition-entry :macro function)))
             (if (and entry (listp (svref entry 0))) (values (svref entry 0) t) (values nil nil))))
          ((null f) (values nil nil))
          ((typep f 'generic-function)
           (values (egcl-mop:generic-function-lambda-list f) t))
          ((and name (nth-value 1 (ordinary-lambda-list name f)))
           (values (ordinary-lambda-list name f) t))
          (t
           (let ((arity (getf (egcl-ext:explain-optimization f) :arity)))
             (if arity
                 (flet ((arg (i) (intern (format nil "ARG~D" i) :egcl-ports)))
                   (destructuring-bind (required . maximum) arity
                     (values (append (loop for i below required collect (arg i))
                                     (when (and maximum (> maximum required))
                                       (cons '&optional (loop for i from required below maximum
                                                              collect (arg i))))
                                     (unless maximum (list '&rest (intern "MORE" :egcl-ports))))
                             t)))
                 (values nil nil)))))))

(defparameter *definition-kinds*
  '(:function :generic-function :macro :compiler-macro :variable :constant :symbol-macro
    :class :structure :condition :type :setf-expander :method-combination :package))

(defun specializer-name (specializer)
  (if (typep specializer 'class)
      (class-name specializer)
      (list 'eql (egcl-mop:eql-specializer-object specializer))))

(defun definition-key (object kind)
  ;; The (KIND . NAME) keys OBJECT may be recorded under, most likely first.
  (cond ((typep object 'method)
         (let ((gf (egcl-mop:method-generic-function object)))
           (and gf (list (cons :method (list (egcl-mop:generic-function-name gf)
                                             (method-qualifiers object)
                                             (mapcar #'specializer-name
                                                     (egcl-mop:method-specializers object))))))))
        ((typep object 'generic-function)
         (list (cons :generic-function (egcl-mop:generic-function-name object))))
        ((functionp object)
         (let ((name (nth-value 2 (function-lambda-expression object))))
           (and name (list (cons :function name)))))
        ((typep object 'class)
         (let ((name (class-name object)))
           (mapcar (lambda (k) (cons k name)) '(:class :structure :condition))))
        ((packagep object) (list (cons :package (package-name object))))
        ((and (stringp object) (eq kind :package)) (list (cons :package object)))
        (kind (list (cons kind (if (eq kind :package) (string object) object))))
        (t (mapcar (lambda (k) (cons k (if (eq k :package) (string object) object)))
                   *definition-kinds*))))

(defun definition-source (name &optional kind)
  "Where NAME was defined: the file's namestring, the character offset of
the top-level form and the form path, or NIL. NAME is a function name,
symbol or package name, or a function, generic function, method, class
or package. KIND is one of :FUNCTION :GENERIC-FUNCTION :MACRO
:COMPILER-MACRO :VARIABLE :CONSTANT :SYMBOL-MACRO :CLASS :STRUCTURE
:CONDITION :TYPE :SETF-EXPANDER :METHOD-COMBINATION :PACKAGE or
:METHOD, with NAME (GENERIC-NAME QUALIFIERS SPECIALIZER-NAMES). Without
KIND, the first kind of definition found."
  (dolist (key (definition-key name kind) nil)
    (let ((entry (gethash key *definitions*)))
      (when (and entry (svref entry 1))
        (return (values (svref entry 1) (svref entry 2) (svref entry 3)))))))

;;; Frames. A backtrace is captured from the thread's Lisp frames, as
;;; PRINT-THREAD-BACKTRACE records them, innermost first. Each frame
;;; keeps its code's printed name, definition number and offset, and,
;;; for a DEFUN compiled at DEBUG 2 or more, the arguments it received.
;;; Inside CALL-WITH-DEBUGGING-ENVIRONMENT the frames are captured once,
;;; so the indices COMPUTE-BACKTRACE gives stay valid.

;;; At DEBUG 2 or more each DEFUN binds this to ((NAME . ARGUMENTS) .
;;; outer entries) around its body (compiler/bootstrap/expand.lisp).
(defvar *frame-arguments* nil)

;; Key each active scope by the exact argument stack cons, not by
;; function name. Only the selected activation's readers ever run.
(defvar *frame-locals* nil)

(defun %debug-scope (key names hidden reader)
  (cons (list key names hidden reader) *frame-locals*))

(defvar *debugger-frames* nil)

(defstruct (frame (:constructor make-frame (index text definition offset tier inline-p operation origin)) (:copier nil))
  index text definition offset tier inline-p operation origin
  (bindings :unavailable) (arguments nil) (arguments-p nil) activation)

(defun parse-frame-line (line)
  ;; Preserve the physical index until binding records have been matched.
  ;; The displayed indices exclude the debugger's own frames.
  (let ((colon (position #\: line)) (open (search " [definition " line :from-end t)))
    (when (and colon open (>= open (+ colon 2)))
      (let* ((index (parse-integer line :end colon :junk-allowed t))
             (text (subseq line (+ colon 2) open))
             (plus (position #\+ line :start open))
             (close (position #\] line :start open))
             (tier (search " [T" line :start2 open))
             (inline (search "[inline op " line :start2 open))
             (op (search "op " line :start2 open))
             (origin (and op (search " body " line :start2 op))))
        (when (and index close (< (+ open 13) close)
                   (if inline (and op origin) (and plus (< (+ open 13) plus close))))
          (make-frame index text
                      (parse-integer line :start (+ open 13) :end (if inline close (1- plus)) :junk-allowed t)
                      (and plus (parse-integer line :start (1+ plus) :end close :junk-allowed t))
                      (and tier (parse-integer line :start (+ tier 3) :junk-allowed t))
                      (and inline t)
                      (and op (parse-integer line :start (+ op 3) :junk-allowed t))
                      (and origin (parse-integer line :start (+ origin 6) :junk-allowed t))))))))

(defun index-frame-bindings (words)
  ;; Slot zero contains the backtrace text. Records follow in groups of
  ;; four (physical index, symbol, bound flag, value), innermost first.
  ;; Preserve repeated LET* and PROGV bindings, including unbound ones.
  (when words
    (let ((table (make-hash-table)))
      (loop for i from (- (length words) 4) downto 1 by 4
            for name = (svref words (1+ i))
            unless (eq (symbol-package name) (find-package "EGCL-PORTS"))
              do (push (list name (plusp (svref words (+ i 2))) (svref words (+ i 3)))
                       (gethash (svref words i) table)))
      table)))

(defparameter *frame-boundaries*
  '("EGCL-PORTS::CAPTURE-FRAMES" "EGCL-PORTS::COMPUTE-BACKTRACE"
    "EGCL-PORTS::CALL-WITH-DEBUGGING-ENVIRONMENT"))

(defun capture-frames (&optional (boundaries *frame-boundaries*) locals)
  ;; The frames below the innermost one named in BOUNDARIES, renumbered
  ;; from 0, with arguments matched by name to DEBUG 2 entries.
  (let* ((words nil)
         (text (with-output-to-string (out)
                 (setf words (egcl-thread:print-thread-backtrace
                              (egcl-thread:current-thread) :stream out :count 100000
                              :bindings locals))))
         (bindings (index-frame-bindings words))
         (lines (with-input-from-string (in text)
                  (read-line in nil)
                  (loop for line = (read-line in nil) while line
                        for parsed = (parse-frame-line line) when parsed collect parsed)))
         (cut (position-if (lambda (entry) (member (frame-text entry) boundaries :test #'string=))
                           lines))
         (entries *frame-arguments*))
    (when cut
      (setf lines (nthcdr (1+ cut) lines))
      ;; The boundary's callers inside this file, and the image's call
      ;; adapter (#:LAMBDAn) below them, are not the caller's frames.
      (loop while (and lines (or (member (frame-text (first lines)) boundaries :test #'string=)
                                 (eql 0 (search "#:LAMBDA" (frame-text (first lines))))))
            do (pop lines)))
    (loop for frame in lines for index from 0
          for name = (frame-name-from-text (frame-text frame))
          for physical = (not (frame-inline-p frame))
          for match = (and physical name (member name entries :key #'car :test #'equal))
          do (when (and physical bindings)
               (setf (frame-bindings frame) (gethash (frame-index frame) bindings)))
             (setf (frame-index frame) index)
             (when match
               (setf (frame-arguments frame) (copy-list (cdar match))
                     (frame-activation frame) (and locals match)
                     (frame-arguments-p frame) t
                     entries (cdr match))))
    lines))

(defun frame-name-from-text (text)
  (let* ((setf-p (and (> (length text) 5) (string= "SETF-" text :end2 5)))
         (start (if setf-p 5 0))
         (colons (search "::" text :start2 start)))
    (when colons
      (let* ((home (subseq text start colons))
             (package (and (string/= home "#") (find-package home)))
             (symbol (and package (find-symbol (subseq text (+ colons 2)) package))))
        (and symbol (if setf-p (list 'setf symbol) symbol))))))

(defun call-with-debugging-environment (function)
  "Call FUNCTION with the frames below this call captured once, so that
COMPUTE-BACKTRACE gives the same frames, with the same indices, until it
returns. A Swank backend's CALL-WITH-DEBUGGING-ENVIRONMENT."
  (let ((*debugger-frames* (coerce (capture-frames) 'vector)))
    (funcall function)))

(defun compute-backtrace (start end)
  "The frames from index START below END, or to the outermost when END is
NIL, innermost first. Frame 0 is the caller of COMPUTE-BACKTRACE, or of
CALL-WITH-DEBUGGING-ENVIRONMENT when inside one."
  (check-type start (integer 0))
  (check-type end (or null (integer 0)))
  (let* ((frames (or *debugger-frames* (coerce (capture-frames) 'vector)))
         (end (min (length frames) (or end (length frames)))))
    (if (< start end) (coerce (subseq frames start end) 'list) nil)))

(defun frame-name (frame)
  "The name of the function FRAME runs, a symbol or (SETF symbol), or
NIL. A name that does not resolve to a symbol is returned as a string."
  (let ((text (frame-text frame)))
    (or (frame-name-from-text text)
        (and (string/= text "<lambda>") text))))

(defun frame-function (frame)
  "The current definition of FRAME's function name, or NIL."
  (let ((name (frame-name-from-text (frame-text frame))))
    (and name (not (and (symbolp name) (or (special-operator-p name) (macro-definition name))))
         (ignore-errors (fdefinition name)))))

(defun frame-arguments-available-p (frame)
  "True when FRAME-ARGUMENTS knows FRAME's arguments: its function was
compiled with DEBUG 2 or more."
  (frame-arguments-p frame))

(defun print-frame (frame stream)
  "Print FRAME as a call: (NAME ARG...), or (NAME ...) without arguments."
  (let ((name (frame-name frame)) (*print-length* (or *print-length* 10)) (*print-level* (or *print-level* 4)))
    (if (frame-arguments-p frame)
        (format stream "(~S~{ ~S~})" (or name :lambda) (frame-arguments frame))
        (format stream "(~S ...)" (or name :lambda))))
  frame)

;;; A debugger session keeps the signalling stack and restart objects
;;; live. Other stacks are snapshots only. No command evaluates input.
(defvar *debugger-exit* nil)
(defvar *in-terminal-debugger* nil)

(defvar egcl-ext::*terminal-debugger* nil)

;; Only DEBUG 3 bodies call %DEBUG-POINT. A STEP form or the outermost
;; instrumented call owns the execution's step request. Neither another
;; thread nor a different fiber can consume it.
(defvar *frame-locations* nil)
(defvar *retry-frames* nil)
(defvar *step-control* nil)
(defvar *at-debug-point* nil)
(defvar *breakpoints* nil)
(defvar *breakpoint-lock* (egcl-thread:make-mutex :name "Source breakpoints"))

(defun breakpoint-key (target line)
  (cond ((symbolp target)
         (when line (error "Use a pathname for a line breakpoint."))
         target)
        ((typep line '(integer 1)) (list (namestring (truename target)) line))
        (t (error "A file breakpoint needs a positive line number."))))

(defun set-breakpoint (target &optional line)
  "Stop at entry to a DEBUG 3 function or before a body form at a file and line."
  (let ((key (breakpoint-key target line)))
    (egcl-thread:with-mutex (*breakpoint-lock*)
      (pushnew key *breakpoints* :test #'equal))
    t))

(defun clear-breakpoint (target &optional line)
  "Remove the specified function or file and line breakpoint."
  (let ((key (breakpoint-key target line)))
    (egcl-thread:with-mutex (*breakpoint-lock*)
      (setf *breakpoints* (remove key *breakpoints* :test #'equal)))
    t))

(defun clear-breakpoints ()
  (egcl-thread:with-mutex (*breakpoint-lock*) (setf *breakpoints* nil)))

(defun print-debug-site (site out)
  (destructuring-bind (number file line op &optional column) site
    (when (and file line) (format out "~A:~D~@[:~D~]  " file line column))
    (format out "form ~D~@[  ~S~]~%" number op)))

(defun %debug-point (site)
  (let* ((entry (first *frame-locations*))
         (key (car entry))
         (first (null (cdr entry)))
         (mode (car *step-control*)))
    (setf (cdr entry) site)
    (when (and egcl-ext::*terminal-debugger* (not *in-terminal-debugger*)
               (or (eq mode :step)
                   (and mode (loop for tail on (cdr *step-control*) thereis (eq key tail)))
                   (and first (member (caar key) *breakpoints*))
                   (and (third site) *breakpoints*
                        (member (list (second site) (third site)) *breakpoints* :test #'equal)))
               (interactive-stream-p *standard-input*))
      (setf (car *step-control*) nil (cdr *step-control*) nil)
      (let ((*at-debug-point* t))
        (break "Stopped in ~S" (caar key))))))

(defun debugger-resume (line out)
  (let ((restart (and (or *at-debug-point* (string= line "continue"))
                      (find-restart 'continue))))
    (cond ((and (null restart) (string= line "continue"))
           (format out "No CONTINUE restart.~%"))
          ((null restart) (format out "Stepping requires a source stop.~%"))
          (t
           (let ((key (caar *frame-locations*)))
             (cond ((string= line "step") (setf (car *step-control*) :step))
                   ((string= line "next")
                    (setf (car *step-control*) :next (cdr *step-control*) key))
                   ((string= line "out")
                    (setf (car *step-control*) :out (cdr *step-control*) (cdr key)))))
           (invoke-restart restart)))))

(defun debugger-index (text)
  (when (and (plusp (length text)) (every #'digit-char-p text))
    (parse-integer text)))

(defun debugger-frame (frame out)
  (format out "~&  ~D  " (frame-index frame))
  (print-frame frame out)
  (if (frame-inline-p frame)
      (format out "  [inlined] [T~D]" (frame-tier frame))
      (format out "  [definition ~D +~D]~@[ [T~D]~]"
              (frame-definition frame) (frame-offset frame) (frame-tier frame)))
  (format out "~@[ [op ~D]~]~%" (frame-operation frame)))

(defun frame-operation-source (frame)
  "Return the source form for the mapped Core operation, its file, line
and column, and whether the callable still matches the captured body.
Unavailable fields are NIL. Coordinates are one-based."
  (let ((op (frame-operation frame))
        (fn (frame-function frame)))
    (when (and op fn)
      (multiple-value-bind (form line column same)
          (funcall (find-symbol "RESIDENT-FRAME-SOURCE" "EGCL.XC")
                   fn (frame-origin frame) op)
        (let ((file (and line (definition-source fn))))
          (values form file (and file line) (and file column) same))))))

(defun debugger-source (frame out)
  (let ((site (and frame (cdr (assoc (frame-activation frame) *frame-locations*)))))
    (when site (return-from debugger-source (print-debug-site site out)))
    (when (and frame (frame-operation frame))
      (multiple-value-bind (form file line column same) (frame-operation-source frame)
        (unless same
          (return-from debugger-source (format out "Source unavailable for this version.~%")))
        (when form
          (when file (format out "~A:~D:~D  " file line column))
          (return-from debugger-source (format out "~S~%" form)))))
    (multiple-value-bind (file pos path) (and frame (definition-source (frame-function frame)))
      (if file
          (format out "Current definition in ~A at character ~D~@[ (form ~S)~].~%" file pos path)
          (format out "No recorded definition source.~%")))))

(defun debugger-restarts (restarts out)
  (when restarts
    (format out "~&~A~%" (egcl-ext::%repl-paint :heading "Restarts:"))
    (loop for r in restarts for i from 0
          do (format out "  ~A [~A] ~A~%" (egcl-ext::%repl-paint :number (format nil "~D:" i))
                     (restart-name r) r))))

(defun debugger-threads (threads out)
  (loop for thread in threads for i from 0 do
    (format out "~&  ~D  ~A  ~A~%" i (or (egcl-thread:thread-name thread) "<unnamed>")
            (cond ((eq thread (egcl-thread:current-thread)) "current")
                  ((egcl-thread:thread-alive-p thread) "alive")
                  (t "finished")))))

(defun debugger-fibers (fibers out)
  (unless fibers (format out "~&No fibers.~%"))
  (loop for fiber in fibers for i from 0
        for carrier = (egcl-fiber:fiber-carrier-thread fiber) do
    (format out "~&  ~D  ~A  ~A~@[  on ~A~]~%" i
            (or (egcl-fiber:fiber-name fiber) "<unnamed>")
            (egcl-fiber:fiber-state fiber)
            (and carrier (egcl-thread:thread-name carrier)))))

(defun debugger-trace (frames out)
  (loop for f in frames repeat 30 do (debugger-frame f out))
  (when (> (length frames) 30)
    (format out "~&~D more frames. Use frame N to inspect one.~%" (- (length frames) 30))))

(defun debugger-locals (frame out)
  (let* ((key (and frame (frame-activation frame)))
         (scopes (and key (loop for entry in *frame-locals*
                                when (eq (first entry) key) collect (cdr entry))))
         (seen nil) (shown nil))
    (if scopes
        (progn
          (loop for (names hidden reader) in scopes do
            (setf seen (append hidden seen))
            (loop for name in names for value in (funcall reader)
                  unless (member name seen) do
                    (push name seen)
                    (setf shown t)
                    (format out "~&  ~S = ~S~%" name value)))
          (unless shown (format out "No lexical variables.~%")))
        (format out "Locals unavailable. Use DEBUG 3 on the stopped stack.~%"))))

(defun debugger-specials (frame out)
  (let ((bindings (and frame (frame-bindings frame))))
    (cond ((eq bindings :unavailable)
           (format out "Dynamic bindings unavailable on this stack.~%"))
          ((null bindings) (format out "No dynamic bindings in this frame.~%"))
          (t (loop for (name bound value) in bindings do
               (format out "~&  ~S = " name)
               (if bound (format out "~S~%" value) (write-line "<unbound>" out)))))))

(defun debugger-help (out)
  (format out "~&bt             show the stopped stack
frame N        select a frame and show arguments
up / down      move to caller / callee
locals         inspect lexical values (DEBUG 3)
specials       show dynamic bindings made by this frame, innermost first
source         show the selected source location
step / next    step into / over the current body form
out            run to a caller's next body form
retry          restart the selected DEBUG 3 frame with its entry arguments
continue       run until another breakpoint
breakpoints    list function and line breakpoints
threads        list native threads
thread N       inspect a thread stack
fibers         list fibers and carriers
fiber N        inspect a suspended fiber
restarts       list available restarts
N              invoke restart N
abort          ~A~%"
          (if *debugger-exit* "return to the top level" "signal an error in this worker")))

(defun debugger-snapshot (text out)
  ;; The runtime returns copied names and offsets. Never associate the
  ;; signalling thread's dynamic argument bindings with another stack.
  (with-input-from-string (input text)
    (write-line (read-line input nil "") out)
    (loop with index = 0
          for line = (read-line input nil) while line
          for frame = (parse-frame-line line)
          when frame collect (progn (setf (frame-index frame) index) (incf index) frame))))

(defun debugger-command (line frames selected stopped threads fibers restarts out)
  (let* ((split (position-if (lambda (ch) (member ch '(#\Space #\Tab))) line))
         (command (subseq line 0 split))
         (arg (and split (string-trim '(#\Space #\Tab) (subseq line split))))
         (index (and arg (debugger-index arg)))
         (number (debugger-index line)))
    (cond ((or (string= line "help") (string= line "?"))
           (debugger-help out))
          ((string= line "bt") (debugger-trace frames out))
          ((string= line "specials") (debugger-specials (nth selected frames) out))
          ((string= line "locals") (debugger-locals (nth selected frames) out))
          ((or (string= command "frame") (string= line "up") (string= line "down"))
           (let* ((n (cond ((string= line "up") (1+ selected))
                           ((string= line "down") (1- selected))
                           (t index)))
                  (frame (and n (<= 0 n) (< n (length frames)) (nth n frames))))
             (if frame
                 (progn (setf selected n) (debugger-frame frame out)
                        (unless (frame-arguments-available-p frame)
                          (format out "Arguments unavailable. Compile with DEBUG 2 to retain them.~%")))
                 (format out "No such frame.~%"))))
          ((member line '("step" "next" "out" "continue") :test #'string=)
           (debugger-resume line out))
          ((string= line "retry")
           (let* ((frame (nth selected frames))
                  (key (and frame (frame-activation frame))))
             (if (and key (member key *retry-frames*))
                 (throw key nil)
                 (format out "Retry unavailable for this frame.~%"))))
          ((string= line "breakpoints")
           (format out "~&Breakpoints: ~S~%" *breakpoints*))
          ((string= line "source") (debugger-source (nth selected frames) out))
          ((string= line "threads") (debugger-threads threads out))
          ((string= line "fibers") (debugger-fibers fibers out))
          ((string= command "thread")
           (let ((thread (and index (< index (length threads)) (nth index threads))))
             (cond ((null thread) (format out "No such thread.~%"))
                   ((eq thread (egcl-thread:current-thread))
                    (setf frames stopped selected 0)
                    (debugger-trace frames out))
                   ((not (egcl-thread:thread-alive-p thread)) (format out "Thread finished.~%"))
                   (t (let ((text (with-output-to-string (stream)
                                    (egcl-thread:print-thread-backtrace thread :stream stream :count 200 :timeout 2))))
                        (setf frames (debugger-snapshot text out) selected 0)
                        (debugger-trace frames out))))))
          ((string= command "fiber")
           (let ((fiber (and index (< index (length fibers)) (nth index fibers))))
             (cond ((null fiber) (format out "No such fiber.~%"))
                   ((eq fiber (egcl-fiber:current-fiber))
                    (setf frames stopped selected 0)
                    (debugger-trace frames out))
                   ((eq (egcl-fiber:fiber-state fiber) :suspended)
                    (let ((text (with-output-to-string (stream)
                                  (egcl-fiber:print-fiber-backtrace fiber :stream stream :count 200))))
                      (setf frames (debugger-snapshot text out) selected 0)
                      (debugger-trace frames out)))
                   (t (format out "Fiber is not suspended.~%")))))
          ((string= line "restarts") (debugger-restarts restarts out))
          (number (format out "No such restart.~%"))
          (t (format out "Unknown command. Type help for commands.~%")))
    (values selected frames)))

(defun debugger-frames ()
  ;; Hide the condition protocol itself. Preserve every older frame,
  ;; including recursive calls and anonymous user functions.
  (let ((frames (capture-frames '("EGCL-PORTS::TERMINAL-DEBUGGER") t)))
    (loop while (and frames (member (frame-text (car frames))
                                   '("EGCL-CONDITIONS::%NO-DEBUGGER"
                                     "EGCL-CONDITIONS::%INVOKE-DEBUGGER"
                                     "EGCL-CONDITIONS::%BREAK"
                                     "EGCL-PORTS::%DEBUG-POINT"
                                     "EGCL-CONDITIONS::%DISPATCH"
                                     "EGCL-CONDITIONS::%ERROR") :test #'string=))
          do (let ((name (frame-text (pop frames))))
               ;; ERROR can arrive through the image's rest-argument adapter.
               (when (and (string= name "EGCL-CONDITIONS::%ERROR") frames
                          (eql 0 (search "#:LAMBDA" (frame-text (car frames)))))
                 (pop frames))))
    ;; A breakpoint can leave call adapters above the source frame.
    ;; Match the activation, including for recursive calls to the same name.
    (when *at-debug-point*
      (setf frames (or (member (caar *frame-locations*) frames :key #'frame-activation)
                       frames)))
    (loop for frame in frames for i from 0 do (setf (frame-index frame) i))
    frames))

(defvar *terminal-owner* (egcl-thread:make-mutex :name "Terminal debugger"))
(defun terminal-debugger (condition)
  ;; Only an explicit stop should take over the terminal on a worker.
  ;; Unhandled errors keep their normal join and fiber result protocol.
  (unless (or *in-terminal-debugger* (typep condition 'storage-condition)
              (and (null *debugger-exit*) (typep condition 'error))
              (not (interactive-stream-p *standard-input*)))
    (egcl-thread:with-mutex (*terminal-owner*)
      (terminal-debugger-loop condition))))

(defun terminal-debugger-loop (condition)
  (let* ((*in-terminal-debugger* t) (*print-circle* t) (*print-length* 10) (*print-level* 4)
         (*print-base* 10) (*read-base* 10) (*print-radix* nil)
         (out *error-output*)
         (threads (egcl-thread:all-threads)) (fibers (egcl-fiber:list-all-fibers))
         (stopped (debugger-frames)) (frames stopped) (selected 0)
         (restarts (compute-restarts condition)))
    (format out "~&~A ~A~%Thread ~A~@[  fiber ~A~]~%"
            (egcl-ext::%repl-paint :alarm (format nil "Debugger invoked on ~A:" (type-of condition)))
            condition
            (or (egcl-thread:thread-name (egcl-thread:current-thread)) "<unnamed>")
            (let ((fiber (egcl-fiber:current-fiber)))
              (and fiber (or (egcl-fiber:fiber-name fiber) "<unnamed>"))))
    (when frames (debugger-frame (first frames) out))
    (when *at-debug-point* (print-debug-site (cdar *frame-locations*) out))
    (debugger-restarts restarts out)
    (loop
      (write-string (egcl-ext::%repl-paint
                     :prompt (format nil "Frame ~D | help, restart number or Enter ~A: " selected
                                     (if *debugger-exit* "for top level" "to abort worker")))
                    out)
      (finish-output out)
      (let* ((line (string-downcase (string-trim '(#\Space #\Tab #\Return)
                                                 (read-line *standard-input* nil ""))))
             (number (debugger-index line)))
        (cond ((or (zerop (length line)) (string= line "abort"))
               (if *debugger-exit* (throw *debugger-exit* nil)
                   (error "Worker break aborted")))
              ((and number (< number (length restarts)))
               (invoke-restart-interactively (nth number restarts)))
              (t (handler-case
                     (multiple-value-setq (selected frames)
                       (debugger-command line frames selected stopped threads fibers restarts out))
                   (error (c) (format out "~&Inspection failed. ~A~%" c)))))))))

(defun call-with-terminal-debugger (thunk hook)
  ;; Workers have independent special bindings. Share the terminal
  ;; callback only for the duration of interactive evaluation, keeping
  ;; the toplevel escape and all restart objects local to their stack.
  (let ((*debugger-exit* (gensym))
        (previous egcl-ext::*terminal-debugger*))
    (unwind-protect
         (progn
           (setf egcl-ext::*terminal-debugger* #'terminal-debugger)
           (catch *debugger-exit*
             (handler-bind ((error (lambda (condition)
                                     (funcall hook condition)
                                     (terminal-debugger condition))))
               (funcall thunk))))
      (setf egcl-ext::*terminal-debugger* previous))))

;;; As SB-THREAD:TERMINATE-THREAD: unwind THREAD at its next safepoint,
;;; running its UNWIND-PROTECT cleanups. JOIN-THREAD then signals an
;;; error, as for a thread that failed. A parked thread wakes for it.
(defun terminate-thread (thread)
  "Make THREAD unwind and exit at its next safepoint."
  (check-type thread egcl-thread:thread)
  ;; The main thread has no thread function to leave.
  (when (eq thread (first (egcl-thread:all-threads)))
    (error "Cannot terminate the main thread"))
  (if (eq thread (egcl-thread:current-thread))
      (throw :egcl-thread-unhandled :egcl-thread-unhandled)
      (when (egcl-thread:thread-alive-p thread)
        (handler-case
            (egcl-thread:interrupt-thread
             thread (lambda () (throw :egcl-thread-unhandled :egcl-thread-unhandled)))
          (error () nil))))
  thread)

(import '(set-breakpoint clear-breakpoint clear-breakpoints) :egcl-ext)
(export '(set-breakpoint clear-breakpoint clear-breakpoints) :egcl-ext)

(import '(terminate-thread) :egcl-thread)
(export '(terminate-thread) :egcl-thread)
(import '(compute-backtrace call-with-debugging-environment frame frame-p frame-index
          frame-name frame-function frame-tier frame-inline-p frame-operation frame-operation-source
          frame-arguments frame-arguments-available-p print-frame)
        :egcl-ext)
(export '(compute-backtrace call-with-debugging-environment frame frame-p frame-index
          frame-name frame-function frame-tier frame-inline-p frame-operation frame-operation-source
          frame-arguments frame-arguments-available-p print-frame)
        :egcl-ext)

(import '(function-lambda-list definition-source clear-definition-sources
          *source-tracking-policy* *source-file* *source-position*)
        :egcl-ext)
(export '(function-lambda-list definition-source clear-definition-sources
          *source-tracking-policy* *source-file* *source-position*)
        :egcl-ext)
(in-package :cl-user)
