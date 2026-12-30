;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Standalone T1 file linker.
(in-package #:egcl.xc)

(defun cold-libraries (s)
  (setup-cold-world s)
  (let ((w (session-world s)))
      (list (cons (world-reader-package w)
                  (lambda () (reader-library-source (cold-reader-source) (cold-syntax-source))))
            (cons (world-package-library w) #'cold-package-source)
            (cons (world-mop-package w) #'cold-mop-source)
            (cons (world-input-package w) #'cold-input-source)
            (cons (world-number-package w) #'cold-number-source)
            (cons (world-sequence-package w) #'cold-sequence-source)
            (cons (world-condition-package w) #'cold-condition-source)
            (cons (world-stream-package w) #'cold-stream-source)
            (cons (world-hash-package w) #'cold-hash-source)
            (cons (world-vector-package w) #'cold-vector-source))))

(defun cold-library-session (source)
  ;; Libraries use the same output indices but cannot inherit source
  ;; macros, compiler macros or local declarations.
  (let ((s (new-session (session-world source))))
    (setf (session-layouts s) (session-layouts source)
          (session-layout-order s) (session-layout-order source)
          (session-symbol-pool s) (session-symbol-pool source)
          (session-string-pool s) (session-string-pool source)
          (session-literal-roots s) (session-literal-roots source)
          (session-literal-indices s) (session-literal-indices source)
          (session-helper-installer s) (session-helper-installer source))
    ;; Macros in the embedded compiler use the private library bindings.
    (flet ((bind (name fn)
             (let ((symbol (standard-name s name)))
               (setf (gethash (or (library-binding s symbol) symbol)
                              (session-helpers s)) fn))))
      (bind "ERROR" #'error)
      (bind "APPEND" #'append)
      (bind "NREVERSE" #'nreverse)
      (bind "ASH" #'ash)
      (bind "LOGAND" #'logand))
    (install-conditionals s)
    (install-condition-macros s)
    s))

(defun cold-package-entry (s entry descriptors startup current initializers path truename)
  ;; A compiler image can be entered repeatedly. Publish its registry
  ;; and run the load thunks only on the first entry.
  (let* ((pkg (world-package-library (session-world s)))
         (run (intern "%RUN" pkg)) (registry (intern "*REGISTRY*" pkg))
         (args (gensym)) (store (standard-name s "SETF")))
    (install-definition s
      `(,(standard-name s "DEFUN") ,run (&rest ,args)
         (declare (special ,registry))
         ;; Each entry is a new invocation of the image.
         (,(intern "%INSTALL-ARITY-SIGNALLER" pkg))
         (if (,(intern "%READ-CELL" pkg) ',registry nil) nil
             (progn
               (,store ,registry (,(intern "%LOAD" pkg) ',descriptors ',startup
                                  ',(standard-constant-bindings s)))
               (,store ,(standard-name s "*PACKAGE*")
                       (,(standard-name s "FIND-PACKAGE") ,current))
               (,store ,(standard-name s "*DEFAULT-PATHNAME-DEFAULTS*")
                       (,(intern "%PATHNAME" pkg) (or (,(intern "%GETCWD" pkg)) "")))
               ,@(loop for binding in (standard-stream-bindings s) collect (cons store binding))
               (,store ,(target-symbol (session-world s) "EGCL-FIBER" "*PINNED-BLOCKING-ACTION*") :warn)
               (,store ,(target-symbol (session-world s) "EGCL-EXT" "*INIT-HOOKS*") nil)
               (,store ,(standard-name s "*GENSYM-COUNTER*") 0)
               ,@(loop for binding in (io-bindings s nil) collect (cons store binding))
               ,@(if (and path initializers)
                     (list `(let ,(source-load-bindings s path truename) ,@initializers))
                     initializers)))
         (,(standard-name s "APPLY") (function ,entry) ,args)) nil t)
    run))

(defun emit-release-body (core id)
  (forward-result-calls core)
  ;; Forward single-definition copies, as saved development images do,
  ;; so templates read the original home instead of a fresh temporary.
  ;; T2 and its T1 fallback are both emitted from this Core below.
  (unless (core-function-stack-rest-site core)
    (forward-block-copies core))
  ;; The assigned frame also needs spill space above the Core homes.
  ;; Sparse root maps cover 64 slots, and without them the prologue must
  ;; clear every home. Pack any body that would otherwise miss that limit,
  ;; and every body with a rest area, which always uses dense maps.
  (when (or (> (core-function-homes core) 63) (core-function-rest-p core))
    (pack-local-homes core))
  (when (eq egcl.abi::*machine-target* :aarch64)
    (return-from emit-release-body
      (let* ((machine (build-assigned-machine core id 1))
             (spills (assignment-spill-count (machine-function-assignment machine))))
        (if (> (+ (core-function-homes core) spills) egcl.abi::+home-limit+)
            (progn (fit-home-limit core)
                   (emit-core-t1 core id 1 (not egcl.abi::*profile-t1*)))
            (emit-assigned-aarch64 machine)))))
  ;; s390x has no reductions, readers or image accessor guards yet.
  ;; Compile its assigned body, and keep T1 for one it cannot compile.
  (when (eq egcl.abi::*machine-target* :s390x)
    (return-from emit-release-body
      (or (handler-case
              (let* ((machine (let ((*elide-held-moves* t) (*unpin-call-results* t))
                                (build-assigned-machine core id 1)))
                     (spills (assignment-spill-count (machine-function-assignment machine))))
                (unless (> (+ (core-function-homes core) spills) egcl.abi::+home-limit+)
                  (emit-assigned-s390x machine)))
            (error () nil))
          (progn (fit-home-limit core)
                 (emit-core-t1 core id 1 (not egcl.abi::*profile-t1*))))))
  (let* ((lowered (or (lower-double-reduction core) core))
         (machine (let ((*elide-held-moves* t) (*unpin-call-results* t) (*prefer-ties* t))
                    (declare (special *prefer-ties*))
                    (build-assigned-machine lowered id 1)))
         (spills (assignment-spill-count (machine-function-assignment machine))))
    ;; A body whose homes and spills overflow the frame stays T1.
    (if (> (+ (core-function-homes lowered) spills) egcl.abi::+home-limit+)
        (progn (fit-home-limit core)
               (emit-core-t1 core id 1 (not egcl.abi::*profile-t1*)))
        (emit-assigned-x64 machine :stack-rest-site (core-function-stack-rest-site lowered)
                           :reader-guard (image-accessor-guard lowered)))))

(defun profile-library-helper-p (world name core)
  ;; Keep Core only for bounded library helpers. Heat
  ;; decides which of these helpers justify compilation at run time.
  (when (symbolp name)
    (let ((package (symbol-package name)) (ops (core-function-operations core)))
      (cond ((member name '(+ -))
             ;; The n-ary adapters behind #'+ and #'- fold a rest list.
             ;; T2 can keep that list on the stack and the sum in a register.
             t)
            ((eq package (world-mop-package world))
             (and (<= (length ops) 192)
                  (or (and (<= (length ops) 4) (find :structure ops :key #'second))
                      (find :svref ops :key #'second)
                      (find :save-invoke ops :key #'second))))
            ((eq package (world-package-library world))
             (and (<= (length ops) 192)
                  (loop for op in ops
                        thereis (and (eq (second op) :symbol-cell) (eql (fourth op) 0)))))
            ((eq package (world-number-package world))
             ;; Retain bounded bit operations and decimal character loops.
             (and (not (core-function-rest-p core))
                  (<= (length ops) 128)
                  (loop for op in ops
                        thereis (member (second op)
                                        '(:ash-right :logand :char-code)))))
            ((eq package (world-sequence-package world))
             ;; Retain bounded character and slice operations alongside
             ;; fixed-arity list scans and masked simple-vector loops.
             (and (not (core-function-rest-p core))
                  (<= (length ops) 192)
                  (or (find :char ops :key #'second)
                      (find :char-code ops :key #'second)
                      (loop for op in ops
                            thereis (and (eq (second op) :vector-call)
                                         (member (fourth op) '(:slice :uppercase :lowercase :try-assoc :try-rassoc))))
                      (and (null (core-function-minimum core))
                           (find :jump ops :key #'second)
                           (or (and (<= (length ops) 64)
                                    (find :cdr ops :key #'second)
                                    (find :branch-eq ops :key #'second))
                               (and (find :svref ops :key #'second)
                                    (find :logand ops :key #'second)))))))
            ((eq package (world-input-package world))
             (and (<= (length ops) 256)
                  (or (find :char ops :key #'second)
                      (and (eq (second (first ops)) :structure)
                           (eq (car (fourth (first ops))) :buffer-nonspace)))))
            ((eq package (world-stream-package world))
             (and (<= (length ops) 192)
                  ;; Include bounded character copies as well as buffer
                  ;; allocation and slice extraction.
                  (or (loop for op in ops
                            thereis (case (second op)
                                      (:vector-call (member (fourth op) '(:string :slice)))
                                      (:install-code (eql (fourth op) 4))))
                      (find :char-store ops :key #'second)
                      (find :schar-store ops :key #'second))))
            ((eq package (world-hash-package world))
             (and (<= (length ops) 192)
                  (or (find :logand ops :key #'second)
                      (find :svref ops :key #'second))))))))

(defun retain-accessor-callees (records bodies caller)
  ;; The T1 linker has no optimizing backend. Only filter candidates
  ;; here. T2 verifies the complete accessor and guards its binding.
  (dolist (op (core-function-operations caller))
    (when (and (eq (second op) :call) (<= 5 (length op) 6))
      (let* ((slot (fourth op)) (callee (aref bodies slot))
             (body (core-function-operations callee))
             (test (and (= (length op) 5) (eq (second (car body)) :symbol)))
             (ops (if (or test (and (= (length op) 6) (eq (second (car body)) :copy)))
                      (cdr body) body)))
        (when (and (null (aref records slot)) (eq (second (first ops)) :structure)
                   (eq (first (fourth (first ops))) (cond (test :test) ((= (length op) 5) :read) (t :write)))
                   (eq (second (second ops)) :return) (null (cddr ops)))
          (setf (aref records slot) (pack-linked-core callee)))))))

(defun cold-objects (s stream &optional path truename lambda-form)
  ;; Assign linkage slots at first reference. Process each definition
  ;; immediately while its lexical and compile-time environment is active.
  (let ((unresolved nil) (slots (make-hash-table :test #'equal))
        (heat #+egcl (equal (egcl-ext:getenv "EGCL_T1_HEAT") "1") #-egcl nil)
        (sparse-heat #+egcl (equal (egcl-ext:getenv "EGCL_T1_HEAT") "sparse") #-egcl nil)
        (release #+egcl (equal (egcl-ext:getenv "EGCL_IMAGE_T2") "1") #-egcl nil)
        (archive nil) (*image-accessors* nil)
        (names (make-array 8 :adjustable t :fill-pointer 0))
        (bodies (make-array 8 :adjustable t :fill-pointer 0))
        (initializers nil) (entry nil) (serial 0) (source-session s)
        (seen-generics nil)
        (startup (public-package-names (session-world s)))
        (start-package (public-package-name (session-world s) (world-current (session-world s))))
        (world (session-world s)))
    (labels ((expander-definition-p (op)
               ;; The resident compiler needs these at its own compile
               ;; time; the cold image keeps no expander tables.
               (member op (mapcar (lambda (x) (standard-name s x))
                                  '("DEFMACRO" "DEFINE-MODIFY-MACRO" "DEFINE-COMPILER-MACRO"
                                    "DEFTYPE" "DEFSETF" "DEFINE-SETF-EXPANDER"))))
             (private-name (prefix)
               ;; Keep compiler-owned identities independent of host GENSYM
               ;; activity. MAKE-SYMBOL still allocates a fresh identity.
               (make-symbol (format nil "~A~D" prefix (incf serial))))
             (slot (name)
               (or (gethash name slots)
                   (let ((base (if (consp name) (second name) name)))
                     ;; EVAL is supplied by a resident compiler. A file can
                     ;; refer to it even in a standalone load-only unit.
                     (when (or (eq name (standard-name s "EVAL"))
                               (and (consp name) (member base (list (standard-name s "CLASS-NAME")
                                                              (standard-name s "DOCUMENTATION"))))
                               (not (member (symbol-home (session-world s) base)
                                            '("COMMON-LISP" "KEYWORD") :test #'equal)))
                       (vector-push-extend nil bodies)
                       (setf (gethash name slots)
                             (cons name (vector-push-extend name names)))))))
             (primitive (name)
               (or (gethash name slots)
                   (let ((body (primitive-adapter s name #'slot)))
                     (when body
                       (vector-push-extend body bodies)
                       (setf (gethash name slots)
                             (cons name (vector-push-extend name names)))))))
             (needed (pkg)
               (some (lambda (name)
                       (eq pkg (symbol-package (if (consp name) (second name) name))))
                     names))
             (lift (compile-body)
               (let* ((name (private-name "LAMBDA")) (index (cdr (slot name))))
                 (setf (aref bodies index) (funcall compile-body name))
                 index))
             (define (form)
               (let* ((name (second form)) (index (cdr (slot name))))
                 (when (aref bodies index) (error "Duplicate definition ~S" name))
                 (setf (aref bodies index) (lower-seed s form #'slot :primitive-slot #'primitive :lift #'lift))
                 index))
             (initializer (body id)
               (declare (ignore id))
               (let ((name (private-name "INIT")))
                 (push (list name) initializers)
                 (list (standard-name s "DEFUN") name nil body)))
             (register-plan (plan)
               ;; The dispatch entry and MOP must share one literal root.
               (let ((name (generic-plan-name plan)))
                 (define (initializer
                          `(,(mop-symbol s "%REGISTER-GENERIC")
                            (function ,(or (library-binding s name) name))
                            ',(generic-plan-state plan) ',name
                            ',(generic-plan-lambda-list plan)) nil))))
             (accept (form id)
               ;; The file driver consumes each action immediately.
               (setf (aref (session-actions s) (1- id)) nil)
               ;; Plans are pushed as the source is read. Keep their
               ;; position relative to class definitions and load forms,
               ;; but wait for all method rows before emitting the roots.
               (when (eq s source-session)
                 (loop for tail = (world-generics world) then (cdr tail)
                       until (or (null tail) (eq tail seen-generics))
                       unless (standard-generic-name-p s (generic-plan-name (car tail)))
                         do (push (cons :register (car tail)) initializers))
                 (setf seen-generics (world-generics world)))
               (cond ((eq (car form) (standard-name s "DEFUN")) (define form))
                     ((eq (car form) (standard-name s "DEFPACKAGE"))
                      (define (initializer
                               (list (intern "%PUBLISH-PACKAGE" (world-package-library world))
                                     (string (second form))
                                     (list (standard-name s "QUOTE")
                                           (loop for (key . args) in (cddr form)
                                                 when (eq key :local-nicknames) append
                                                 (mapcar (lambda (pair) (mapcar #'string pair)) args)))) id)))
                     ((eq (car form) (standard-name s "IN-PACKAGE"))
                      (define (initializer
                               (list (standard-name s "SETF") (standard-name s "*PACKAGE*")
                                     (list (intern "%RESOLVE" (world-package-library world))
                                           (string (second form)))) id)))
                     ((and (eq s source-session) (expander-definition-p (car form)))
                      ;; A computed TYPEP or SUBTYPEP needs the type at run
                      ;; time even if no source is ever compiled.
                      (when (and (eq (car form) (standard-name s "DEFTYPE"))
                                 (symbolp (second form)) (world-mop-package world))
                        (define (initializer (runtime-type-form s form nil) id)))
                      ;; Keep the definition in source order until we know
                      ;; whether this unit has a resident compiler.
                      (push form initializers))
                     ((special-definition-p s (car form))
                      (when (cddr form)
                        (let* ((name (second form))
                               (store (list (standard-name s "SETF") name (third form)))
                               (marker (private-name "UNBOUND"))
                               (read (intern "%READ-CELL" (world-package-library world))))
                          (define (initializer
                                   (if (eq (car form) (standard-name s "DEFVAR"))
                                       `(if (eq (,read ',name ',marker) ',marker) ,store nil)
                                       store)
                                   id)))))
                     ((not (member (car form)
                                   (mapcar (lambda (x) (standard-name s (symbol-name x)))
                                           '(defmacro define-compiler-macro deftype
                                             defconstant declaim
                                             defsetf define-setf-expander define-modify-macro))))
                      (error "Unsupported cold load action ~S" (car form))))))
      #+egcl
      (unless stream
        (return-from cold-objects
          (interactive-compiler s slots names bodies #'slot #'lift #'primitive)))
      (unwind-protect
           (progn (setf (session-on-action s) #'accept
                        (session-load-initializer s) #'initializer)
                  (let ((libraries (cold-libraries s)))
                    (if lambda-form
                        (define (list* (standard-name s "DEFUN")
                                       (intern "MAIN" (world-current world)) (cdr lambda-form)))
                        (process-source s stream))
                    ;; Private libraries use the target's initial features.
                    (setf (world-feature-reader world) nil)
                    (emit-generic-entries s)
                    ;; Discover function designators inside quoted lists
                    ;; before package initialization adds the CL exports.
                    ;; Sequence fallbacks may invoke a quoted predicate even
                    ;; when no source body contains an explicit FUNCALL.
                    (when (or (needed (world-sequence-package world))
                              (gethash (library-binding s (standard-name s "FDEFINITION")) slots)
                              (gethash (library-binding s (standard-name s "SYMBOL-FUNCTION")) slots)
                              (some (lambda (body)
                                      (and body
                                           (some (lambda (op)
                                                   (member (second op) '(:invoke :save-invoke :invoke-packet)))
                                                 (core-function-operations body))))
                                    bodies))
                      (encode-literal-graph s)
                      (loop for sym across (session-symbol-pool s)
                            for binding = (library-binding s sym)
                            do (if binding (slot binding) (primitive sym))))
                    (let ((repl (intern "%RESIDENT-REPL" (lookup-package world "EGCL-EXT")))
                          (loader (library-binding s (standard-name s "LOAD")))
                          (compiler (library-binding s (standard-name s "COMPILE-FILE"))))
                      (if (not (or (gethash repl slots) (gethash loader slots) (gethash compiler slots)))
                          (let ((actions (reverse initializers)))
                            (setf initializers nil)
                            (dolist (action actions)
                              (cond ((eq (car action) :register) (register-plan (cdr action)))
                                    ((not (expander-definition-p (car action)))
                                     (push action initializers)))))
                        (let ((source s) (current (world-current world))
                              (user-actions initializers)
                              (key (intern "LIBRARY-HELPER" (lookup-package world "EGCL-PRIM"))))
                          (unwind-protect
                               (progn
                                 (setf s (cold-library-session source)
                                       (session-load-initializer s) #'initializer
                                       (gethash key (session-macros s)) (gethash key (session-macros source))
                                       initializers nil)
                                 ;; EGCL.XC first exists after its DEFPACKAGE action.
                                 ;; Keep the rewrite private to this embedded source.
                                 (setf (session-on-action s)
                                       (lambda (form id)
                                         (accept form id)
                                         (when (and (eq (car form) (standard-name s "DEFPACKAGE"))
                                                    (equal (string (second form)) "EGCL.XC"))
                                           (install-standard-name-transform s (lookup-package world "EGCL.XC"))
                                           (setf (session-on-action s) #'accept))))
                                 (with-input-from-string (input (cold-resident-source))
                                   (process-source s input))
                                 (initialization-plan s)
                                 (dolist (plan (world-generics world))
                                   (when (standard-generic-name-p s (generic-plan-name plan))
                                     (register-plan plan)))
                                 ;; The new resident session needs declarations,
                                 ;; including DEFVARs without initializers. The
                                 ;; values themselves stay in the saved cells.
                                 (let ((specials (append (session-load-specials source)
                                                         (session-load-specials s))))
                                   (define (initializer
                                            (list (standard-name s "SETF")
                                                  (intern "*LINKED-SPECIALS*" (lookup-package world "EGCL.XC"))
                                                  (list 'quote specials)) nil)))
                                 (when (or heat (and sparse-heat (gethash repl slots)))
                                   (setf archive (vector (if heat 1 2) nil))
                                   (define (initializer
                                            (list (standard-name s "SETF")
                                                  (intern "*LINKED-CORE*" (lookup-package world "EGCL.XC"))
                                                  (list 'quote archive)) nil)))
                                 (when (gethash repl slots)
                                   (define `(,(standard-name s "DEFUN") ,repl (&optional reporter step)
                                              (,(intern "RESIDENT-REPL" (lookup-package world "EGCL.XC"))
                                               (,(intern "%TTY-INPUT" (world-input-package world))) reporter step))))
                                 (define `(,(standard-name s "DEFUN") ,(standard-name s "EVAL") (form)
                                            (,(intern "EVALUATE-SOURCE" (lookup-package world "EGCL.XC")) form)))
                                 (define `(,(standard-name s "DEFUN") ,compiler (&rest args)
                                            (apply (function ,(intern "COMPILE-SOURCE" (lookup-package world "EGCL.XC"))) args)))
                                 (define `(,(standard-name s "DEFUN") ,loader (&rest args)
                                            (apply (function ,(intern "LOAD-SOURCE" (lookup-package world "EGCL.XC"))) args)))
                                 (define (initializer
                                          (list (standard-name s "SETF") (standard-name s "*PACKAGE*")
                                                (list (intern "%RESOLVE" (world-package-library world))
                                                      start-package)) nil))
                                 (let ((register (intern "REGISTER-SOURCE-MACRO" (lookup-package world "EGCL.XC"))))
                                   (dolist (action (reverse user-actions))
                                     (cond ((eq (car action) :register) (register-plan (cdr action)))
                                           ((expander-definition-p (car action))
                                            (define (initializer (list register (list 'quote action)) nil)))
                                           (t (push action initializers))))))
                            (setf s source (world-current world) current)))))
                    (setf entry (find-symbol "MAIN" (world-current world)))
                    (let ((main (gethash entry slots)))
                      (unless (and main (aref bodies (cdr main)))
                        (error "Missing MAIN definition")))
                    ;; The source may refer to functions supplied by later
                    ;; loads. Signal only on invocation. Private library links
                    ;; still have to resolve during the link below.
                    (dotimes (i (length names))
                      (let* ((name (aref names i))
                             (base (if (consp name) (second name) name)))
                        (when (and (not (aref bodies i))
                                   (public-package-name world (symbol-package base)))
                          (when lambda-form (error "Unknown seed callee ~S" name))
                          (push name unresolved)
                          (let ((args (private-name "ARGS")))
                            (define `(,(standard-name s "DEFUN") ,name (&rest ,args)
                                       (,(standard-name s "APPLY")
                                        (,(standard-name s "FDEFINITION") ',name) ,args)))))))
                    ;; Numeric and sequence errors reach reporting and stream
                    ;; endpoints after the package library's turn has passed.
                    (when (or (needed (world-reader-package world))
                              (needed (world-mop-package world))
                              (needed (world-number-package world))
                              (needed (world-condition-package world))
                              (needed (world-hash-package world))
                              (needed (world-sequence-package world))
                              (needed (world-input-package world))
                              (needed (world-stream-package world))
                              (some (lambda (sym) (position sym (session-symbol-pool s))) (session-io-specials s))
                              (position (standard-name s "*PACKAGE*") (session-symbol-pool s))
                              (position (target-symbol world "EGCL-EXT" "*INIT-HOOKS*") (session-symbol-pool s))
                              (position (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*") (session-symbol-pool s))
                              (position (standard-name s "*GENSYM-COUNTER*") (session-symbol-pool s)))
                      (slot (library-binding s (standard-name s "FIND-PACKAGE"))))
                    ;; The cold wrapper is emitted after library selection.
                    (when (needed (world-package-library world))
                      (dolist (binding (standard-stream-bindings s))
                        (slot (car (second binding)))))
                    (let ((current (world-current world)) (source s)
                          (package-session nil) (package-target nil))
                      (unwind-protect
                          (progn
                           ;; A later library can need an earlier one, as
                           ;; the vector library needs MIN. Repeat until no
                           ;; further library is needed.
                           (loop with loaded = nil
                                 for progress = nil do
                           (dolist (library libraries)
                             (when (and (not (member (car library) loaded)) (needed (car library)))
                               (push (car library) loaded)
                               (setf progress t)
                               (setf s (cold-library-session source)
                                     (session-on-action s) #'accept
                                     (world-current world) (car library))
                               (with-input-from-string (input (funcall (cdr library)))
                                 (process-source s input))
                               (when (eq (car library) (world-mop-package world))
                                 (emit-initialization-state s))
                               (when (eq (car library) (world-package-library world))
                                 ;; Reserve the wrapper now so outer dynamic
                                 ;; bindings still surround package setup.
                                 (setf package-session s package-target entry
                                       entry (intern "%RUN" (car library)))
                                 (slot entry))
                               (when (eq (car library) (world-number-package world))
                                 (let ((args (gensym)) (run (intern "%RUN" (car library))))
                                   (install-definition s
                                     `(,(standard-name s "DEFUN") ,run (&rest ,args)
                                        (let ((,(intern "*GENERATOR*" (car library)) nil))
                                          (,(standard-name s "APPLY") (function ,entry) ,args))) nil t)
                                   (setf entry run)))
                               (when (eq (car library) (world-condition-package world))
                                 (emit-condition-constructors s)
                                 (let ((args (gensym)) (run (condition-symbol s "%RUN")))
                                   (install-definition s
                                     `(,(standard-name s "DEFUN") ,run (&rest ,args)
                                        (let ((,(condition-symbol s "*RESTARTS*") nil)
                                              (,(condition-symbol s "*ASSOCIATIONS*") nil))
                                          (,(standard-name s "CATCH") ',(condition-symbol s "%UNHANDLED")
                                            (,(standard-name s "APPLY") (function ,entry) ,args)))) nil t)
                                   (setf entry run)))))
                                 until (not progress))
                           ;; Later libraries can introduce &KEY names.
                           ;; Publish their exact identities in KEYWORD.
                           (when package-session
                             (setf s package-session
                                   (world-current world) (world-package-library world))
                             (cold-package-entry s package-target (package-descriptors world)
                                                 startup start-package
                                                 (reverse initializers) path truename)
                             (setf initializers nil)))
                        (setf (world-current world) current s source)))))
        (setf (session-on-action s) nil (session-load-initializer s) nil))
      (let* ((pair (gethash entry slots))
             (args (gensym "ARGS"))
             (start (cond ((null pair) (error "Missing MAIN definition"))
                          ((null initializers) (cdr pair))
                          (t (define `(,(standard-name s "DEFUN") ,(private-name "START") (&rest ,args)
                                        ,@(nreverse initializers)
                                        (,(standard-name s "APPLY") (function ,entry) ,args))))))
             (objects (make-array (length names))))
        (dotimes (i (length names))
          (unless (aref bodies i)
            (let ((name (aref names i)))
              (if (consp name) (error "Undefined setter ~S" (second name))
                  (error "Undefined function ~S" name)))))
        (link-structures s bodies (lambda (name) (cdr (gethash name slots))))
        ;; Count only the linked unit. Transient helpers reuse definition 1.
        ;; A sparse archive uses the same definition numbers as the
        ;; complete unit. Keep direct structure accessors of profiled
        ;; helpers available for inlining without profiling each accessor.
        ;; Do this before the emission loop releases earlier callees.
        (when (and (or release (and sparse-heat archive)) (eq egcl.abi::*machine-target* :x64))
          (setf *image-accessors* (make-array (length names) :initial-element nil))
          (dotimes (i (length names))
            (let ((core (aref bodies i)))
              (setf (aref *image-accessors* i)
                    (or (instance-reader-descriptor core)
                        (x64-predicate-descriptor core)
                        (x64-writer-descriptor core))))))
        (when archive
          (let ((records (make-array (length names) :initial-element nil)))
            (setf (aref archive 1) records)
            (when (and sparse-heat (eq egcl.abi::*machine-target* :x64))
              (dotimes (i (length names))
                (when (profile-library-helper-p world (aref names i) (aref bodies i))
                  (retain-accessor-callees records bodies (aref bodies i)))))))
        (dotimes (i (length names))
          (let* ((core (aref bodies i)) (name (aref names i))
                 (egcl.abi::*profile-t1*
                   (cond (heat :arithmetic)
                         ((and archive (profile-library-helper-p world name core)) :heat)))
                 (saved (and sparse-heat (eq egcl.abi::*machine-target* :x64)))
                 ;; The other ports compact frames but keep dense root
                 ;; maps, which their T1 templates emit. ppc64le and
                 ;; wasm64 T1 have no heat counter for each body, so those
                 ;; builds are not sparse.
                 (compact (or (and sparse-heat (member egcl.abi::*machine-target* '(:x64 :s390x :aarch64)))
                              (and (not heat) (member egcl.abi::*machine-target* '(:ppc64le :wasm64)))))
                 (plain (and compact (not egcl.abi::*profile-t1*)
                             (not (core-function-stack-rest-site core)))))
            ;; Forward single-definition copies even in small frames.
            ;; Profiled helpers keep the original recovery layout.
            (when plain (forward-block-copies core))
            ;; Compact before emitting T1 and retaining Core so both tiers
            ;; agree on recovery homes. T2 can add a stack rest area
            ;; even to a small set of homes. Beyond 16 words frame
            ;; references also need a full displacement on x86-64.
            (when (and (or (eq egcl.abi::*profile-t1* :heat) compact)
                       (or (core-function-stack-rest-site core)
                           (> (core-function-homes core) 16)))
              (pack-local-homes core))
            (setf (aref objects i)
                  (coerce (if release
                              (emit-release-body core (1+ i))
                              (emit-seed core (1+ i) 1 (and plain saved #'saved-t1-roots)))
                          'simple-vector))
            (when (and archive egcl.abi::*profile-t1*)
              (setf (aref (aref archive 1) i) (pack-linked-core core)))
            (setf (aref bodies i) nil)))
        ;; Direct references can call a signaling stub, but a stub does
        ;; not establish a global function binding.
        (dolist (name unresolved) (remhash name slots))
        (values objects start names slots release)))))

#+egcl
(defun cold-lambda (s stream)
  (let* ((world (session-world s)) (form (read-target world stream)))
    (unless (and (consp form) (eq (car form) 'lambda)
                 (eq stream (read-target world stream nil stream)))
      (error "Expected one lambda expression"))
    ;; Read exactly one lambda with read-time evaluation disabled. Share
    ;; file-mode library discovery and linking, including macro helpers.
    (cold-objects s stream nil nil form)))

(defun cold-unit-fields (s objects entry names slots &optional (start 0) release)
  ;; Same wire order as PREVIEW-OUTPUT. Keep large byte vectors intact.
  ;; The driver writes words and length-prefixed UTF-8 strings or blobs.
  (let* ((w (session-world s)) (fields (make-array 256 :adjustable t :fill-pointer 0))
         (edges (encode-literal-graph s start))
         (features (symbol-index s (standard-name s "*FEATURES*")))
         (keywords (loop for k in (world-features w) collect (symbol-index s k)))
         (symbols (session-symbol-pool s)) (strings (session-string-pool s)))
    (labels ((field (value) (vector-push-extend value fields))
             (identity-fields (name)
               (let ((base (if (consp name) (second name) name)))
                 (field (or (symbol-home w base) #xffffffff))
                 (field (if (consp name) (format nil "(SETF ~A)" (symbol-name base))
                            (symbol-name base))))))
      (field (length objects))
      (field entry)
      (field (length symbols))
      (loop for sym across symbols
            for binding = (gethash (or (library-binding s sym) sym) slots)
            for writer = (gethash (list (standard-name s "SETF") sym) slots)
            do (identity-fields sym)
               (field (if binding (1+ (cdr binding)) 0))
               (field (if writer (1+ (cdr writer)) 0)))
      (field features)
      (dolist (name '("*HANDLERS*" "%UNHANDLED"))
        (let ((index (position (condition-symbol s name) symbols)))
          (field (if index (1+ index) 0))))
      (field (length keywords))
      (map nil #'field keywords)
      (field (length strings))
      (map nil #'field strings)
      (field (length (session-literal-roots s)))
      (field (ash (length edges) -1))
      (map nil #'field edges)
      ;; Keep obsolete external FORMAT plan counts invalid.
      (field (if release #x80000000 0))
      (dotimes (i (length objects))
        (identity-fields (aref names i))
        (field 1) ; conservatively enable cons collection for file units
        (field (aref objects i)))
      (coerce fields 'simple-vector))))

#+egcl
(defvar *interactive-compiler* nil)

#+egcl
(defun main (source &optional filep package)
  (when (eq filep 2)
    ;; The dump request has no user source. Do not freeze its directory.
    (unless source (setf *default-pathname-defaults* nil))
    (unless *interactive-compiler*
      (setf *interactive-compiler* (cold-objects (cold-session) nil)))
    (return-from main (funcall *interactive-compiler* source package)))
  (let ((session (cold-session)))
    ;; Only trusted source files install the read-time evaluator.
    (when filep
      (let ((world (session-world session)))
        (setf (world-evaluator world)
              (lambda (form) (funcall (compile-helper session nil (list form))))
              (world-literal-validator world)
              (lambda (world value)
                ;; Objects with MAKE-LOAD-FORM are rebuilt at load time instead.
                (unless (load-form-tree-p value) (literal-graph world value))))))
    (with-input-from-string (input source)
      (if filep
          (let* ((world (session-world session))
                 ;; File mode carries the absolute input spelling and
                 ;; resolved filename. Genesis rebuilds stay path-free.
                 (path (and (stringp filep) filep))
                 (*compile-file-pathname* (and path (read-physical-path world path)))
                 (*compile-file-truename* (and path (read-physical-path world package)))
                 (*features* (copy-list (world-features world))))
            (setf (world-feature-reader world) (lambda () *features*))
            (multiple-value-bind (objects entry names slots release)
                (let ((*register-file-structures* (and path t)))
                  (cold-objects session input path package))
              (cold-unit-fields session objects entry names slots 0 release)))
          (multiple-value-bind (objects entry names slots) (cold-lambda session input)
            (when (> (length objects) 1)
              (return-from main (cold-unit-fields session objects entry names slots)))
            (let ((edges (encode-literal-graph session)))
              (values objects
                      (coerce (session-symbol-pool session) 'simple-vector)
                      (coerce (session-string-pool session) 'simple-vector)
                      (length (session-literal-roots session))
                      (coerce edges 'simple-vector)
                      entry)))))))
