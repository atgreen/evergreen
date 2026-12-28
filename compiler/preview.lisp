;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The preview runs this cross-compiler on the bootstrap host. The only
;;; output on fd 1 is a private stream of names and native EGC1 bodies.
(in-package #:egcl.xc)

(defun source-line (stream offset)
  ;; SBCL file positions are byte offsets, including in UTF-8 source.
  ;; Only pay for line counting on the diagnostic path.
  (with-open-file (bytes (pathname stream) :element-type '(unsigned-byte 8))
    (1+ (loop repeat offset count (eql (read-byte bytes nil nil) 10)))))

(defun preview-source (session input)
  (let* ((world (session-world session))
         (*source-offsets* (make-hash-table :test #'eq)))
    (handler-bind
        ((error
           (lambda (condition)
             (declare (ignore condition))
             ;; A failed source lookup must not mask the compiler error.
             (ignore-errors
               (let* ((pos (or (gethash *source-form* *source-offsets*) (file-position input)))
                      (op (and (consp *source-form*) (car *source-form*)))
                      (name (and (consp (cdr *source-form*)) (second *source-form*))))
                 (format *error-output* "~A:~D: in ~A" (pathname input) (source-line input pos)
                         (gethash (world-current world) (world-names world)))
                 (when (and op (symbolp op))
                   (format *error-output* " ~A" (symbol-name op))
                   (when (and name (symbolp name))
                     (format *error-output* " ~A" (symbol-name name))))
                 (terpri *error-output*))))))
      (process-source session input))))

(defparameter *preview-features*
  ;; Android keeps :LINUX for the kernel and adds :ANDROID for bionic.
  (append (list :egcl :common-lisp :package-local-nicknames)
          (case egcl.abi::*target-os*
            (:windows (list :windows :win32))
            (:darwin (list :unix :darwin :bsd))
            (:wasm (list :unix))
            (t (list :unix :linux)))
          (when (eq egcl.abi::*target-os* :android) (list :android))
          ;; ASDF expects :PPC64, which both byte orders share.
          (list egcl.abi::*target-feature*)
          (when (eq egcl.abi::*target-architecture* :ppc64le) (list :ppc64le))
          (list :64-bit egcl.abi::*target-byte-order*)))

(defun install-preview-nicknames (s)
  ;; UIOP calls the public nickname API during macro expansion. Use
  ;; the same target registry as DEFPACKAGE and the source reader.
  (let* ((w (session-world s)) (locals (world-locals w)))
    (flet ((helper (name fn)
             (setf (gethash (target-symbol w "EGCL-EXT" name t) (session-helpers s)) fn)))
      (helper "PACKAGE-LOCAL-NICKNAMES"
              (lambda (owner)
                (loop for (key . pkg) in (gethash (required-target-package w owner) locals)
                      collect (cons (copy-seq key) pkg))))
      (helper "PACKAGE-LOCALLY-NICKNAMED-BY-LIST"
              (lambda (target)
                (let ((pkg (required-target-package w target)))
                  (loop for owner being the hash-keys of locals
                        when (rassoc pkg (gethash owner locals)) collect owner))))
      (helper "ADD-PACKAGE-LOCAL-NICKNAME"
              (lambda (nickname target &optional (owner (world-current w)))
                (let* ((pkg (required-target-package w owner))
                       (name (public-package-name w (required-target-package w target)))
                       (options (list (list :local-nicknames (list nickname name)))))
                  (install-local-nicknames
                   w pkg (local-nickname-bindings w (public-package-name w pkg) pkg
                                                  (target-nicknames w pkg) options))
                  pkg)))
      (helper "REMOVE-PACKAGE-LOCAL-NICKNAME"
              (lambda (nickname &optional (owner (world-current w)))
                (let* ((pkg (required-target-package w owner))
                       (bindings (gethash pkg locals))
                       (pair (assoc (string nickname) bindings :test #'equal)))
                  (when pair
                    (setf (gethash pkg locals) (remove pair bindings))
                    t)))))))

(defun install-preview-helpers (s)
  (install-package-helpers s)
  (install-preview-nicknames s)
  (install-library-helper s)
  (setf (gethash (target-symbol (session-world s) "EGCL-EXT" "RAW-COMMAND-LINE-ARGUMENTS" t)
                 (session-helpers s))
        (lambda () (mapcar #'copy-seq *target-argv*)))
  (setf (gethash (target-symbol (session-world s) "EGCL-EXT" "RUN-PROGRAM" t)
                 (session-helpers s))
        (lambda (command)
          (let ((args (if (stringp command) (list "/bin/sh" "-c" command) command))
                (out (make-string-output-stream)) (err (make-string-output-stream)))
            (unless (and (consp args) (list-length args) (every #'stringp args))
              (error "Expected a command string or nonempty list of strings"))
            (values (host-run-program (car args) (cdr args) out err)
                    (get-output-stream-string out) (get-output-stream-string err)))))
  (setf (gethash (target-symbol (session-world s) "EGCL" "%EXIT" t) (session-helpers s))
        (lambda (&optional (code 0))
          (throw 'target-exit (if (typep code '(signed-byte 63)) (ldb (byte 8 0) code) 0))))
  (setf (gethash (target-symbol (session-world s) "EGCL-EXT" "EXIT") (session-helpers s))
        (lambda (&key (code 0))
          (check-type code (signed-byte 63))
          (throw 'target-exit (ldb (byte 8 0) code))))
  (setf (world-pathname-reader (session-world s)) #'%pathname)
  (let ((table (%make-class-table (lambda (x) (standard-name s (symbol-name x))))))
    (setf (gethash (mop-symbol s "%DEFINE-CLASS") (session-helpers s))
          (lambda (name bases order slots &optional defaults)
            (%install-class table (standard-name s "STANDARD-CLASS") name bases order slots defaults))
          (gethash (standard-name s "CHANGE-CLASS") (session-helpers s))
          (lambda (object class &rest args)
            (%change-instance-class object (if (%meta-p class) class (%lookup-class table class t)) args))
          (gethash (standard-name s "REINITIALIZE-INSTANCE") (session-helpers s))
          (lambda (object &rest args)
            (%check-initargs (%meta-slots (%instance-class object)) args)
            (%reinitialize-fields object args))
          (gethash (standard-name s "MAKE-INSTANCE") (session-helpers s))
          (lambda (class &rest args)
            (%instantiate table (if (%meta-p class) class (%lookup-class table class t)) args))
          (gethash (standard-name s "SLOT-VALUE") (session-helpers s)) #'%slot-value
          (gethash (standard-name s "SLOT-BOUNDP") (session-helpers s)) #'%slot-boundp
          (gethash (standard-name s "SLOT-EXISTS-P") (session-helpers s)) #'%slot-exists-p
          (gethash (standard-name s "SLOT-MAKUNBOUND") (session-helpers s)) #'%slot-makunbound
          (gethash (list (standard-name s "SETF") (standard-name s "SLOT-VALUE")) (session-helpers s))
          (lambda (value object name) (%write-slot object name value))
          (gethash (standard-name s "CLASS-OF") (session-helpers s))
          (lambda (object)
            (if (%instance-p object) (%instance-class object)
              (if (%meta-p object) (%meta-metaclass object)
                (let ((type (typecase object
                              (null 'null) (symbol 'symbol) (cons 'cons)
                              (integer 'integer) (ratio 'ratio) (complex 'complex)
                              (single-float 'single-float) (double-float 'double-float)
                              (character 'character) (string 'string)
                              (bit-vector 'bit-vector) (vector 'vector)
                              (function 'function) (hash-table 'hash-table)
                              (package 'package) (%path 'pathname)
                              (otherwise (error "No bootstrap class for object")))))
                  (%lookup-class table (standard-name s (symbol-name type)) t)))))
          (gethash (standard-name s "CLASS-NAME") (session-helpers s)) #'%class-name
          (gethash (standard-name s "FIND-CLASS") (session-helpers s))
          (lambda (name &optional (errorp t) env)
            (checked-environment s env)
            (%lookup-class table name errorp)))
    (flet ((type-name (x)
             (if (or (null x) (eq x t) (%meta-p x)) x
                 (or (find-if (lambda (name) (eq x (standard-name s (symbol-name name))))
                              '(character standard-char base-char extended-char))
                     (gethash x table)
                     :unknown))))
      (setf (gethash (standard-name s "SUBTYPEP") (session-helpers s))
            (lambda (a b &optional env)
              (checked-environment s env)
              (let ((left (if (%meta-p a) a (gethash a table)))
                    (right (if (%meta-p b) b (gethash b table))))
                (if (and left right)
                    (%subtypep left right)
                    (%subtypep (type-name a) (type-name b))))))))
  (let ((defaults (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*")))
    (proclaim `(special ,defaults))
    (pushnew defaults (session-special-names s))
    (setf (gethash defaults (session-compile-values s))
          (%pathname (namestring (truename "./")))))
  (flet ((resolve (designator operation)
           (let* ((path (%pathname designator))
                  (base (symbol-value (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*")))
                  (file (merge-pathnames (%namestring path) (%namestring base)))
                  (result (case operation
                            (:directory
                             (return-from resolve
                               (mapcar (lambda (p) (%pathname (namestring p))) (directory file))))
                            (:date (return-from resolve (file-write-date file)))
                            (:probe (probe-file file))
                            (otherwise (truename file)))))
             (when result (%pathname (namestring result))))))
    (setf (gethash (standard-name s "TRUENAME") (session-helpers s))
          (lambda (path) (resolve path nil))
          (gethash (standard-name s "PROBE-FILE") (session-helpers s))
          (lambda (path) (resolve path :probe))
          (gethash (standard-name s "DIRECTORY") (session-helpers s))
          (lambda (path) (resolve path :directory))
          (gethash (standard-name s "FILE-WRITE-DATE") (session-helpers s))
          (lambda (path) (resolve path :date))))
  (setf (gethash (standard-name s "OPEN") (session-helpers s))
        (lambda (path &rest options &key element-type &allow-other-keys)
          (let ((base (symbol-value (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*"))))
            (cond ((eq element-type (standard-name s "CHARACTER"))
                   (setf (getf options :element-type) 'character))
                  ((equal element-type (list (standard-name s "UNSIGNED-BYTE") 8))
                   (setf (getf options :element-type) '(unsigned-byte 8))))
            (apply #'open (merge-pathnames (%namestring path) (%namestring base)) options))))
  (setf (gethash (standard-name s "USER-HOMEDIR-PATHNAME") (session-helpers s))
        (lambda (&optional host) (%home-path (host-home-directory) host))
        (gethash (standard-name s "TRANSLATE-LOGICAL-PATHNAME") (session-helpers s))
        #'%translate-logical-pathname
        (gethash (standard-name s "ENSURE-DIRECTORIES-EXIST") (session-helpers s))
        (lambda (path &key verbose)
          (let* ((base (symbol-value (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*")))
                 (file (merge-pathnames (%namestring path) (%directory-namestring base))))
            (values path (nth-value 1 (ensure-directories-exist file :verbose verbose)))))
        (gethash (standard-name s "COMPILE-FILE-PATHNAME") (session-helpers s))
        (lambda (input &rest keys)
          (apply #'%compilation-path (symbol-value (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*"))
                 input keys))
        (gethash (standard-name s "MAKE-PATHNAME") (session-helpers s)) #'%make-pathname
        (gethash (standard-name s "PATHNAME-HOST") (session-helpers s)) #'%pathname-host
        (gethash (standard-name s "PATHNAME-DEVICE") (session-helpers s)) #'%pathname-device
        (gethash (standard-name s "PATHNAME-DIRECTORY") (session-helpers s)) #'%pathname-directory
        (gethash (standard-name s "PATHNAME-NAME") (session-helpers s)) #'%pathname-name
        (gethash (standard-name s "PATHNAME-TYPE") (session-helpers s)) #'%pathname-type
        (gethash (standard-name s "PATHNAME-VERSION") (session-helpers s)) #'%pathname-version
        (gethash (standard-name s "PATHNAME-MATCH-P") (session-helpers s)) #'%pathname-match-p
        (gethash (standard-name s "TRANSLATE-PATHNAME") (session-helpers s)) #'%translate-pathname
        (gethash (standard-name s "WILD-PATHNAME-P") (session-helpers s)) #'%wild-pathname-p
        (gethash (standard-name s "PATHNAMEP") (session-helpers s)) #'%pathnamep
        (gethash (standard-name s "PARSE-NAMESTRING") (session-helpers s)) #'%parse-namestring
        (gethash (standard-name s "PATHNAME") (session-helpers s)) #'%pathname
        (gethash (standard-name s "NAMESTRING") (session-helpers s)) #'%namestring
        (gethash (standard-name s "DIRECTORY-NAMESTRING") (session-helpers s)) #'%directory-namestring
        (gethash (standard-name s "FILE-NAMESTRING") (session-helpers s)) #'%file-namestring
        (gethash (standard-name s "RANDOM") (session-helpers s)) #'%random
        (gethash (standard-name s "PARSE-INTEGER") (session-helpers s)) #'%parse-integer
        (gethash (standard-name s "DIGIT-CHAR-P") (session-helpers s)) #'%digit-char-p
        (gethash (standard-name s "PLUSP") (session-helpers s)) #'%plusp))

(defun preview-unit (stream entry evalp providers &optional inspect filename)
  (let* ((w (make-world :features *preview-features*))
         (*generator* nil)
         (s (new-session w))
         (numbers (define-package w "EGCL-NUMBERS" :use '("CL")))
         (lambdas (define-package w "EGCL-LAMBDA"))
         (library (define-package w "EGCL-ARRAY" :use '("CL")))
         (readers (define-package w "EGCL-READER" :use '("CL")))
         (inputs (define-package w "EGCL-INPUT" :use '("CL")))
         (streams (define-package w "EGCL-STREAMS" :use '("CL")))
         (packages (define-package w "EGCL-PACKAGES" :use '("CL")))
         (source-path nil) (source-true nil)
         (requested nil) (descriptors nil) (current-package nil) (initializers nil)
         (mop (define-package w "EGCL-CLOS" :use '("CL")))
         (conditions (define-package w "EGCL-CONDITIONS" :use '("CL")))
         (sequences (define-package w "EGCL-SEQUENCE" :use '("CL")))
         (hashes (define-package w "EGCL-HASH" :use '("CL")))
         (literal-edges nil) (root-count 0)
         (user-cores (make-hash-table))
         (exports nil) (observations (make-hash-table))
         (slots (make-hash-table :test #'equal)) (definitions (make-hash-table :test #'equal))
         (names (make-array 16 :adjustable t :fill-pointer 0)))
    ;; Keep private constructors outside the source reader's package map.
    (setf (world-input-package w) inputs (world-reader-package w) readers)
    (remhash "EGCL-READER" (world-packages w))
    (remhash "EGCL-INPUT" (world-packages w))
    (setf (world-vector-package w) library (world-hash-package w) hashes)
    (setf (world-sequence-package w) sequences)
    (setf (world-condition-package w) conditions (world-stream-package w) streams)
    (setf (world-mop-package w) mop (world-package-library w) packages)
    (remhash "EGCL-PACKAGES" (world-packages w))
    (setf (world-number-package w) numbers)
    (remhash "EGCL-NUMBERS" (world-packages w))
    ;; The trusted source driver replaces S between providers. Resolve it
    ;; at read time so #. sees exactly the current compile-time bindings.
    (setf (world-evaluator w)
          (lambda (form) (funcall (compile-helper s nil (list form)))))
    (install-preview-helpers s)
    (install-conditionals s)
    (import (list (intern "%INPUT-P" inputs) (intern "%OUTPUT-P" streams)
                  (intern "%INPUT-STREAM-TYPE" inputs) (intern "%OUTPUT-STREAM-TYPE" streams)
                  (intern "%INPUT-DIRECTION" inputs) (intern "%INPUT-CLOSED" inputs) (intern "%OUTPUT-CLOSED" streams)
                  (intern "%TABLE-VALUES" hashes) (intern "%TABLE-PAIRS" hashes)
                  (intern "%SIGNAL-RUNTIME-ERROR" conditions)
                  (intern "%INSTANCE-P" mop) (intern "%STRUCTURE-LINEAGE" mop)) packages)
    (import (list (intern "%STREAM-ENDPOINT" packages) (intern "%CLOSE-WRAPPER" packages)
                  (intern "%USER-TERMINATOR-P" packages) (intern "%ECHO-REPLAY" packages)
                  (intern "%ADVANCE-INPUT" packages) (intern "%PHYSICAL-FILENAME" packages) (intern "%EMBEDDED-ENTRY" packages)) inputs)
    (import (list (intern "%INPUT-P" inputs) (intern "%SEND-FILE" inputs) (intern "%INPUT-BINARY" inputs) (intern "%INPUT-MID-LINE" inputs)) streams)
    (import (intern "%STREAM-ENDPOINT" packages) streams)
    (import (list (intern "%BASE-OUTPUT-P" streams) (intern "%STRING-OUTPUT-POSITION" streams)) inputs)
    ;; Arrays of rank other than one belong to the vector library.
    (import (list (intern "%ARRAY-P" library) (intern "%MD-TYPEP" library)) mop)
    (import (intern "%ARRAY-P" library) packages)
    (import (intern "%OCTET-WINDOW" library) inputs)
    (import (list (intern "%ARRAY-P" library) (intern "%MD-SAME-SHAPE" library)
                  (intern "%MD-STORAGE" library))
            sequences)
    ;; The printer writes arrays of rank other than one.
    (import (list (intern "%ARRAY-P" (world-vector-package w)) (intern "%MD-ROWS" (world-vector-package w)))
            streams)
    ;; Gray stream dispatch belongs to the package library.
    (import (list (intern "%GRAY-STREAM-P" packages) (intern "%GRAY" packages)) inputs)
    (import (list (intern "%GRAY-STREAM-P" packages) (intern "%GRAY" packages)) streams)
    (import (intern "%CLOSE-OUTPUT" streams) packages)
    ;; The printer reports conditions for ~A and names them for ~S.
    (import (list (intern "%CONDITION-P" conditions) (intern "%CONDITION-CLASSES" conditions)
                  (intern "%REPORT" conditions) (intern "%RESTART-P" conditions)
                  (intern "%RESTART-TEXT" conditions))
            streams)
    (import (list (intern "%WRITE-CDR" packages) (intern "%READ-FUNCTION" packages)) sequences)
    ;; The shared reader asks the current readtable for user macros.
    (import (list (intern "%USER-READER-MACRO" packages) (intern "%USER-TERMINATOR-P" packages))
            readers)
    (import (intern "%READER-PACKAGE-ERROR" conditions) readers)
    (import (intern "%READ-CELL" packages) conditions)
    (import (intern "%PACKAGE-PREFIX" packages) streams)
    (import (list (intern "%RANDOM-STATE-WORDS" numbers) (intern "%RESTORE-RANDOM-STATE" numbers)) mop)
    (import (list (intern "%COPY-COMPILER-TABLE" hashes)
                  (intern "%CALL-WITH-LOCK" hashes) (intern "%LIVE-TEAM-P" packages)
                  (intern "%READ-CELL" packages) (intern "%READ-FUNCTION" packages)
                  (intern "%STREAM-TYPE" packages) (intern "%CONDITION-P" conditions)
                  (intern "%BASIC-TYPEP" conditions) (intern "%CONDITION-FIELDS" conditions)
                  (intern "%UNBOUND" conditions)
                  (intern "%CONDITION-CLASSES" conditions) (intern "%PROGRAM-ERROR" conditions)
                  (intern "%RESTART-P" conditions)) mop)
    (remhash "EGCL-CLOS" (world-packages w))
    (remhash "EGCL-STREAMS" (world-packages w))
    (install-condition-macros s)
    (seed-conditions s)
    (remhash "EGCL-CONDITIONS" (world-packages w))
    (remhash "EGCL-LAMBDA" (world-packages w))
    (remhash "EGCL-SEQUENCE" (world-packages w))
    (remhash "EGCL-HASH" (world-packages w))
    (remhash "EGCL-ARRAY" (world-packages w))
    (labels ((invokes-p ()
               (loop for body being the hash-values of definitions
                     thereis (loop for (nil op) in (core-function-operations body)
                                   thereis (member op '(:invoke :save-invoke :invoke-packet)))))
             (allocate-slot (name)
               (or (gethash name slots)
                   (setf (gethash name slots) (cons name (vector-push-extend name names)))))
             (lift (compile-body)
               (let* ((name (intern (format nil "LAMBDA-~D" (length names)) lambdas))
                      (index (cdr (allocate-slot name))))
                 (setf (gethash name definitions) (funcall compile-body name))
                 index))
             (primitive-slot (name)
               (or (gethash name slots)
                   (let ((body (primitive-adapter s name #'slot)))
                     (when body
                       (setf (gethash name definitions) body)
                       (allocate-slot name)))))
             (slot (name)
               (unless (or (symbolp name)
                           (and (eq (car name) (standard-name s "SETF"))
                                (= 2 (length name)) (symbolp (second name))))
                 (error "Invalid function name ~S" name))
               (unless (member (symbol-home w (if (consp name) (second name) name)) '(nil "COMMON-LISP" "KEYWORD")
                               :test #'equal)
                 (allocate-slot name)))
             (initializer (body ordinal id)
               ;; Lower the initform now. A later macro definition must not
               ;; affect it. Bind the package that was current at this site.
               (let ((fn (intern (format nil "INIT-~D-~D" ordinal id) lambdas))
                     (home (public-package-name w (world-current w))))
                 (push fn initializers)
                 `(,(standard-name s "DEFUN") ,fn ()
                    (let ((,(standard-name s "*PACKAGE*")
                            (,(standard-name s "FIND-PACKAGE") ,home))
                          ,@(source-load-bindings s source-path source-true))
                      ,body))))

             (source (input ordinal expression &optional package path)
               (setf source-path (when path (namestring (merge-pathnames path)))
                     source-true (when path (namestring (truename input))))
               (when path
                 (setf (gethash (standard-name s "*COMPILE-FILE-PATHNAME*") (session-compile-values s))
                       (read-physical-path w source-path)
                       (gethash (standard-name s "*COMPILE-FILE-TRUENAME*") (session-compile-values s))
                       (read-physical-path w source-true)))
               (if package (setf (world-current w) package) (select-package w "CL-USER"))
               (let ((local nil) (pending nil)
                     (imports
                       (loop for export in exports
                             for name = (core-function-name (inline-export-body export))
                             for observation = (import-inline s export (cdr (slot name)) 1
                                                              (gethash name definitions))
                             when observation collect observation)))
                 (setf (session-load-initializer s)
                       (lambda (body id) (initializer body ordinal id))
                       (session-on-action s)
                       (lambda (form id)
                         (when (and (special-definition-p s (first form)) (cddr form))
                           (let* ((name (second form))
                                  (store `(,(standard-name s "SETF") ,name ,(third form))))
                             (setf form
                                   (initializer
                                    (if (eq (first form) (standard-name s "DEFVAR"))
                                        `(if (,(standard-name s "BOUNDP") ',name) nil ,store)
                                        store)
                                    ordinal id))))
                         (when (eq (first form) (standard-name s "DEFUN"))
                           (let* ((name (second form))
                                  (index (cdr (slot name))))
                             (when (gethash name definitions) (error "Duplicate DEFUN ~S" name))
                             ;; Later macros must not change this expansion.
                             (let* ((core (lower-seed s form #'slot :primitive-slot #'primitive-slot
                                                     :lift #'lift :resolve-symbols (unless package definitions)))
                                    (export (retain-inline s core index (list ordinal id) 1)))
                               (setf (gethash name definitions) core)
                               (push (list index (1+ index) core) local)
                               (when export (push export pending)))))))
                 (if expression
                     (let ((form (read-target w input)) (end (gensym)))
                       (unless (eq end (read-target w input nil end))
                         (error "--eval expects one form"))
                       (process-top-level s (list (standard-name s "DEFUN")
                                                  (target-symbol w nil "MAIN") nil form)))
                     (preview-source s input))
                 (when (and (null package) (= ordinal (length providers)))
                   (emit-generic-entries s))
                 (when (eq package mop) (emit-initialization-state s))
                 (when (eq package packages)
                   (setf entry (package-entry s entry descriptors current-package (reverse initializers))))
                 (when (eq package numbers)
                   (let ((run (intern "%RUN" numbers)) (args (gensym)))
                     (install-definition s
                       `(,(standard-name s "DEFUN") ,run (&rest ,args)
                          (let ((,(intern "*GENERATOR*" numbers) nil))
                            (,(standard-name s "APPLY") (function ,entry) ,args))) nil t)
                     (setf entry run)))
                 (when (eq package conditions)
                   (emit-condition-constructors s)
                   ;; The batch boundary is an ordinary Lisp catch. Unwind
                   ;; through protected bodies before reporting to the host.
                   (let ((run (condition-symbol s "%RUN")) (args (gensym)))
                     (install-definition s
                       `(,(standard-name s "DEFUN") ,run (&rest ,args)
                          (let ((,(condition-symbol s "*RESTARTS*") nil)
                                (,(condition-symbol s "*ASSOCIATIONS*") nil))
                            (,(standard-name s "CATCH") ',(condition-symbol s "%UNHANDLED")
                              (,(standard-name s "APPLY") (function ,entry) ,args)))) nil t)
                     (setf entry run)))
                 (let ((visible (append local imports)))
                   (dolist (record local)
                     (setf (gethash (third record) observations) visible)))
                 (setf exports (append pending exports)))))
      (flet ((fresh-session ()
               ;; Keep the unit's literal indices but discard compile-time bindings.
               (let ((next (new-session w)))
                 (dolist (name (reverse (session-load-specials s)))
                   (declare-target-special next name))
                 (setf (session-load-specials next) (session-load-specials s))
                 (install-conditionals next)
                 (install-preview-helpers next)
                 (install-condition-macros next)
                 (maphash (lambda (name defined)
                            (when (consp name)
                              (setf (gethash name (session-functions next)) defined)))
                          (session-functions s))
                 (setf (session-layouts next) (session-layouts s)
                       (session-layout-order next) (session-layout-order s)
                       (session-symbol-pool next) (session-symbol-pool s)
                       (session-literal-roots next) (session-literal-roots s)
                       (session-literal-indices next) (session-literal-indices s)
                       (session-string-pool next) (session-string-pool s)
                       s next))))
        (loop for path in providers for i from 0 do
          (with-open-file (input path :external-format :utf-8) (source input i nil nil path))
          (fresh-session))
        (source stream (length providers) evalp nil (unless evalp filename))
        (let ((target (target-symbol w nil (string-upcase entry))))
          (unless (gethash target definitions) (error "Missing entry function ~A" entry))
          (setf entry target requested target))
        ;; Include lifted closures and providers. Private libraries linked
        ;; below may need Core operations beyond the old preview backend.
        (loop for core being the hash-values of definitions
              do (setf (gethash core user-cores) t))
        ;; Quoted designators can be nested inside literal lists. Resolve
        ;; their libraries before deciding which private sources to load.
        (when (or (invokes-p)
                  (some (lambda (n) (and (symbolp n) (eq (symbol-package n) sequences))) names)
                  (gethash (library-binding s (standard-name s "FDEFINITION")) slots)
                  (gethash (library-binding s (standard-name s "SYMBOL-FUNCTION")) slots))
          (setf literal-edges (encode-literal-graph s)
                root-count (length (session-literal-roots s)))
          (loop for symbol across (session-symbol-pool s)
                for binding = (library-binding s symbol)
                do (if binding (allocate-slot binding) (primitive-slot symbol))))
        ;; Vector, numeric and sequence errors reach condition reporting, whose
        ;; streams require the earlier package library.
        (when (or (some (lambda (n) (and (symbolp n) (member (symbol-package n) (list inputs streams readers mop numbers sequences conditions hashes library)))) names)
                  (some (lambda (sym) (position sym (session-symbol-pool s))) (session-io-specials s))
                  (position (standard-name s "*PACKAGE*") (session-symbol-pool s))
                  (position (target-symbol w "EGCL-EXT" "*INIT-HOOKS*") (session-symbol-pool s))
                  (position (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*") (session-symbol-pool s))
                  (position (standard-name s "*GENSYM-COUNTER*") (session-symbol-pool s)))
          (allocate-slot (intern "%FIND-PACKAGE" packages)))
        (when (some (lambda (n) (and (symbolp n) (eq (symbol-package n) packages))) names)
          (setf descriptors (package-descriptors w)
                current-package (public-package-name w (world-current w))))
        ;; NTHCDR can signal TYPE-ERROR. Resolve its condition calls
        ;; before deciding whether to load the condition library. A later
        ;; library can need an earlier one, as the vector library needs
        ;; sequence and number functions, so repeat until none is added.
        (let ((loaded nil))
          (loop
            (let ((progress nil))
              (loop for package in (list readers packages mop inputs numbers sequences conditions streams hashes library)
                    for text in (list (reader-library-source *reader-source* *syntax-source*) *package-source* *mop-source* *input-source* *number-source* *sequence-source* *condition-source* *stream-source* *hash-source* *vector-source*)
                    for ordinal from (1+ (length providers))
                    when (and (not (member package loaded))
                              (some (lambda (n) (and (symbolp n) (eq (symbol-package n) package))) names))
                      do (let ((current (world-current w)))
                           (push package loaded)
                           (setf progress t)
                           (fresh-session)
                           (with-input-from-string (input text) (source input ordinal nil package))
                           (setf (world-current w) current)))
              (unless progress (return))))))
      ;; A listing names the requested body, even when execution would
      ;; enter through a private package or condition initializer.
      (let* ((index (gethash (if inspect requested entry) slots))
             ;; Graph encoding interns symbols nested in literal graphs.
             ;; New library roots precede all interior nodes in the stream.
             (edges (if (and literal-edges (= root-count (length (session-literal-roots s))))
                        literal-edges (encode-literal-graph s))))
        (when (invokes-p)
          (map nil #'primitive-slot (session-symbol-pool s)))
        (values s (cdr index)
                (map 'vector (lambda (n) (or (gethash n definitions)
                                             (error "Undefined function ~A" (if (symbolp n) (symbol-name n) n))))
                     names) observations edges user-cores (cdr (gethash requested slots)))))))

(defun lower-closed-returns (cores)
  ;; Only the private preview unit has immutable definitions. A general
  ;; loadable function must still forward the actual count after rebinding.
  (labels ((single-p (core)
             (loop for (id op . operands) in (core-function-operations core)
                   for contract = (egcl.abi::core-contract op)
                   never (and (eq :multiple (egcl.abi::core-contract-result contract))
                              (not (and (eq op :return) (= 1 (length operands)))))))
           (simplify (core)
             (let ((dst (core-function-homes core)) (changed nil))
               (loop for (call ret) on (core-function-operations core)
                     when (and (< dst egcl.abi::+home-limit+) (eq (second call) :save-call)
                               (eq (second ret) :return-saved)
                               (single-p (aref cores (fourth call))))
                       do (setf (second call) :call (third call) dst
                                (cdr ret) (list :return dst) changed t))
               (when changed (incf (core-function-homes core)))
               changed)))
    (loop while (some #'simplify cores))))

(defun reachable-preview-core (core)
  ;; The legacy T2 builder needs an incoming packet depth at every
  ;; label. A nonlocal exit in an expanded sequence loop can leave
  ;; unreachable labels. Keep the original order and T1 recovery IDs.
  (let ((live (make-hash-table)) (ops (core-function-operations core)))
    (dolist (block (cfg-blocks (build-cfg core)))
      (dolist (inst (bb-instructions block))
        (setf (gethash (instruction-id inst) live) t)))
    (if (= (hash-table-count live) (length ops))
        core
        (let ((copy (copy-core-function core)))
          (setf (core-function-operations copy)
                (remove-if-not (lambda (op) (gethash (first op) live)) ops))
          copy))))

(defun preview-output (session entry cores observations edges user-cores tier out &optional requested)
  (let* ((world (session-world session))
         (osr (equal tier "T2-osr"))
         (live (equal tier "T1-live"))
         (all-hot (not (or osr live (equal tier "T1"))))
         (machines (make-array (length cores) :initial-element nil))
         (strings (session-string-pool session))
        (features (symbol-index session (standard-name session "*FEATURES*")))
        (keywords (loop for k in *preview-features* collect (symbol-index session k)))
        (symbols (session-symbol-pool session)))
    (link-structures session cores (lambda (name) (position name cores :key #'core-function-name)))
    ;; A replacement can change the number of values returned.
    (when (and all-hot (zerop (world-replacement-count world)))
      (lower-closed-returns cores))
    (map nil #'forward-result-calls cores)
    (loop for core across cores
          when (> (core-function-homes core) egcl.abi::+home-limit+) do (pack-local-homes core))
    ;; Forced T2 is all-or-nothing. Decline before the first output byte.
    (when all-hot
      (when *graph-check*
        (loop for core across cores for id from 1
              for preview = (and (equal tier "T2") (gethash core user-cores)
                                 (check-t2-support core :general-numbers t))
              do (let ((machine (funcall *graph-check* core id 1
                                         :guard-fixnums (and (equal tier "T2-assigned") :assigned))))
                   (unless preview (setf (aref machines (1- id)) machine))))
        (format *error-output* "verified pruned SSA for ~D definitions~%" (length cores))))
    (labels ((word (n)
               (check-type n (unsigned-byte 32))
               (if (functionp out) (funcall out n)
                   (dotimes (i 4) (write-byte (ldb (byte 8 (* i 8)) n) out))))
             (blob (bytes)
               (word (length bytes))
               (if (functionp out) (funcall out bytes) (write-sequence bytes out)))
             (string-field (name)
               (blob (host-utf-8-octets name)))
             (identity-fields (name)
               (let ((base (if (consp name) (second name) name)))
                 ;; Reserve an absent length for NIL. "" is a valid package name.
                 (let ((home (symbol-home world base)))
                   (if home (string-field home) (word #xffffffff)))
                 (string-field (if (consp name) (format nil "(SETF ~A)" (symbol-name base))
                                   (symbol-name base))))))
      (word (length cores))
      (word entry)
      ;; Keep all initialization wrappers, but compile the requested loop.
      (when osr (word requested))
      (word (length symbols))
      ;; Zero denotes an unbound symbol. Compound SETF names have
      ;; separate bindings and cannot serve as symbol designators.
      (let ((links (make-hash-table :test #'equal)))
        (loop for core across cores for id from 1
              do (setf (gethash (core-function-name core) links) id))
        (loop for symbol across symbols do
          (identity-fields symbol)
          (word (gethash (or (library-binding session symbol) symbol) links 0))
          (word (gethash (list (standard-name session "SETF") symbol) links 0))))
      (word features)
      (dolist (name '("*HANDLERS*" "%UNHANDLED"))
        (let ((index (position (condition-symbol session name) symbols)))
          (word (if index (1+ index) 0))))
      (word (length keywords))
      (map nil #'word keywords)
      (word (length strings))
      (map nil #'string-field strings)
      (word (length (session-literal-roots session)))
      (word (ash (length edges) -1))
      (loop for half across edges do (word half))
      (word 0) ; reserved in the native unit header
      (loop for core across cores for id from 1
            for arity = (core-function-arity core)
            for homes = (core-function-homes core)
            for ops = (core-function-operations core)
            do (identity-fields (core-function-name core))
               (unless (and (<= arity egcl.abi::+home-limit+) (<= homes egcl.abi::+home-limit+))
                 (error "~A needs ~D arguments and ~D homes (limits 1024 and 1024)"
                        (core-function-name core) arity homes))
               (word (cond ((find :cons ops :key #'second) 1)
                           ((some (lambda (op) (member (second op) '(:format :structure :key-call :process-env :install-code :symbol-cell :vector-call
                                                               :store :svstore :char-store :schar-store))) ops) 2) (t 0)))
               (if (and osr (= requested (1- id)))
                   (multiple-value-bind (base hot)
                       (funcall (or egcl.abi::*osr-compiler* (symbol-function 'compile-osr-pair))
                                core id 1)
                     (blob base)
                     (blob hot))
                   (let* ((candidate (and live (gethash core user-cores)
                                          (not (core-function-minimum core))
                                          (not (core-function-rest-p core))
                                          (find :jump ops :key #'second)))
                          (data (and candidate
                                     (ignore-errors
                                       (encode-metadata world (list (packed-core-fields core) nil)))))
                          (*helper-osr* (and data (<= (length data) 65536)))
                          (egcl.abi::*profile-t1* (if *helper-osr* :heat egcl.abi::*profile-t1*)))
                     (blob (emit-core-t1 core id 1))
                     (when live (if *helper-osr* (blob data) (word 0)))))
               (when all-hot
                 (handler-case
                     (blob (if (aref machines (1- id))
                               (or (and (equal tier "T2-assigned")
                                        (fboundp 'emit-assigned-x64)
                                        (eq *graph-emitter* (symbol-function 'emit-assigned-x64))
                                        (guarded-aggregate-reader core id
                                          (lambda (def rev)
                                            (declare (ignore rev))
                                            (aref cores (1- def)))))
                                   (funcall *graph-emitter* (aref machines (1- id))))
                               (funcall (or egcl.abi::*specializer* #'specialize)
                                        (reachable-preview-core core) id 1 (gethash core observations))))
                   (error (e)
                     (error "Cannot compile ~A with ~A: ~A"
                            (core-function-name core) tier e))))))))

(defun preview-adaptive (session entry cores observations edges user-cores tier out)
  ;; Frame the baseline so stdout stays open for subsequent native bodies.
  ;; Collect references to blobs without copying their contents.
  (let ((size 0) chunks
        (eligible (loop for core across cores for id from 1
                        when (gethash core user-cores) collect id)))
    (flet ((collect-chunk (x)
             (incf size (if (integerp x) 4 (length x)))
             (push x chunks))
           (word (n)
             (check-type n (unsigned-byte 32))
             (dotimes (i 4) (write-byte (ldb (byte 8 (* 8 i)) n) out))))
      (preview-output session entry cores observations edges user-cores "T1" #'collect-chunk)
      (word size)
      (dolist (x (nreverse chunks))
        (if (integerp x) (word x) (write-sequence x out)))
      (word (length eligible))
      (mapc #'word eligible)
      (finish-output out)
      (funcall *profile-receiver* cores out (equal tier "auto")))))

(defun preview ()
  (let ((*standard-output* *error-output*) (*print-circle* t)
        (*print-length* 10) (*print-level* 5)
        (out (host-binary-output)))
    (handler-case
        (destructuring-bind (program mode input entry tier &rest providers) (host-argv)
          (declare (ignore program))
          (flet ((compile-input (stream)
                   (multiple-value-bind (s index cores observations edges user-cores requested)
                       (preview-unit stream entry (member mode '("--eval" "--list-eval") :test #'equal)
                                     providers (member mode '("--list-eval" "--list-script") :test #'equal) input)
                     (if (member tier '("auto" "auto-generic") :test #'equal)
                         (preview-adaptive s index cores observations edges user-cores tier out)
                         (progn
                           (preview-output s index cores observations edges user-cores tier out requested)
                           (finish-output out)
                           (when *profile-receiver*
                             (host-close-binary-output out)
                             (funcall *profile-receiver* cores)))))))
            (if (member mode '("--script" "--list-script") :test #'equal)
                (with-open-file (in input :external-format :utf-8) (compile-input in))
                (with-input-from-string (in input)
                  (compile-input in)))))
      (error (e)
        (format *error-output* "egcl: ~A~%" e)
        (host-exit 1)))))

;; A target compile-time exit must leave the host via its driver.
;; This short reply is distinct from the native unit stream.
(let ((status (catch 'target-exit (host-toplevel #'preview) nil)))
  (when status
    (let ((out (host-binary-output)))
      (write-sequence #(69 88 73 84) out) ; EXIT
      (write-byte status out)
      (finish-output out))))
