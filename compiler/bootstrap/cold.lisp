;;; First cold entry. Reuse the running image's syntax identities.
(in-package #:egcl.xc)

#+egcl
(defun emit-cold-helper (unit core)
  ;; Special-variable instructions carry an immediate index into the
  ;; running compiler's globals. The helper's symbol pool is local.
  (dolist (op (core-function-operations core))
    (when (member (second op) '(:bind-special :read-special :write-special))
      (let* ((symbol (aref (session-symbol-pool unit) (fourth op)))
             (index (egcl-prim:pinned-symbol-index symbol)))
        (unless index (error "No compiler binding index for ~S" symbol))
        (setf (fourth op) index))))
  (emit-seed core 1 1))

#+egcl
(defun install-cold-helper (s form env)
  ;; Expansion may recursively compile another helper. Each emitted body
  ;; owns its relocation indices, while syntax and declarations stay shared.
  (let* ((unit (copy-session s))
         (view (copy-environment (checked-environment s env)))
         (*source-environment* view))
    (setf (environment-session view) unit
          (session-symbol-pool unit) (make-array 8 :adjustable t :fill-pointer 0)
          (session-string-pool unit) (make-array 8 :adjustable t :fill-pointer 0)
          (session-literal-roots unit) (make-array 8 :adjustable t :fill-pointer 0)
          (session-literal-indices unit) (make-hash-table :test #'eq))
    (let* ((definition (list* 'defun (gensym "HELPER") (cdr form)))
           (links (make-array 4 :adjustable t :fill-pointer 0))
           (core (lower-seed unit definition
                             (lambda (name)
                               (let ((fn (gethash name (session-helpers s))))
                                 (when fn
                                   (cons name (or (position fn links)
                                                  (vector-push-extend fn links))))))))
           (object (emit-cold-helper unit core)))
      (egcl-prim:install-code
       (coerce object 'simple-vector)
       (vector (coerce links 'simple-vector)
               (coerce (session-symbol-pool unit) 'simple-vector)
               (coerce (session-string-pool unit) 'simple-vector)
               (coerce (session-literal-roots unit) 'simple-vector))))))

#+egcl
(defun cold-session ()
  (let* ((world (%world)) (cl (find-package "CL"))
         (user (find-package "CL-USER")) (keywords (find-package "KEYWORD"))
         (cltl2 (find-package "EGCL-CLTL2")))
    (setf (world-features world) '(:egcl :common-lisp :linux :x86-64)
          (gethash "CL" (world-packages world)) cl
          (gethash "COMMON-LISP" (world-packages world)) cl
          (gethash "EGCL-PRIM" (world-packages world)) (find-package "EGCL-PRIM")
          (gethash "KEYWORD" (world-packages world)) keywords
          (gethash "CL-USER" (world-packages world)) user
          (gethash "COMMON-LISP-USER" (world-packages world)) user
          (gethash (find-package "EGCL-PRIM") (world-names world)) "EGCL-PRIM"
          (gethash keywords (world-names world)) "KEYWORD"
          (gethash user (world-names world)) "COMMON-LISP-USER"
          (gethash cl (world-names world)) "COMMON-LISP"
          (gethash "EGCL-CLTL2" (world-packages world)) cltl2
          (gethash cltl2 (world-names world)) "EGCL-CLTL2"
          (world-current world) user)
    (let ((session (new-session world)))
      (setf (session-helper-installer session) #'install-cold-helper)
      ;; Cold bodies do not share the compiled image's format plan table.
      (remhash 'format (session-compiler-macros session))
      (install-conditionals session)
      session)))

(defun cold-libraries (s)
  (let ((w (session-world s)))
    (flet ((private (name)
             (let ((pkg (define-package w name :use '("CL"))))
               (remhash name (world-packages w))
               pkg)))
      (setf (world-package-library w) (private "EGCL-PACKAGES")
            (world-mop-package w) (private "EGCL-MOP")
            (world-input-package w) (private "EGCL-INPUT")
            (world-number-package w) (private "EGCL-NUMBERS")
            (world-vector-package w) (private "EGCL-ARRAY")
            (world-hash-package w) (private "EGCL-HASH")
            (world-sequence-package w) (private "EGCL-SEQUENCE")
            (world-stream-package w) (private "EGCL-STREAMS")
            (world-condition-package w) (private "EGCL-CONDITIONS"))
      (import (list (condition-symbol s "%CONDITION-P")
                    (condition-symbol s "%CONDITION-CLASSES"))
              (world-mop-package w))
      (import (intern "%TABLE-VALUES" (world-hash-package w)) (world-package-library w))
      (import (intern "%WRITE-CDR" (world-package-library w)) (world-sequence-package w))
      ;; Destructuring checks in native expanders signal in the compiler.
      (setf (gethash (library-binding s (standard-name s "ERROR")) (session-helpers s)) #'error)
      (install-place-macros s)
      (install-condition-macros s)
      (seed-conditions s)
      (list (cons (world-package-library w) #'cold-package-source)
            (cons (world-mop-package w) #'cold-mop-source)
            (cons (world-input-package w) #'cold-input-source)
            (cons (world-number-package w) #'cold-number-source)
            (cons (world-sequence-package w) #'cold-sequence-source)
            (cons (world-condition-package w) #'cold-condition-source)
            (cons (world-stream-package w) #'cold-stream-source)
            (cons (world-hash-package w) #'cold-hash-source)
            (cons (world-vector-package w) #'cold-vector-source)))))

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
          (session-helper-installer s) (session-helper-installer source)
          (gethash (library-binding s (standard-name s "ERROR")) (session-helpers s)) #'error)
    (remhash (standard-name s "FORMAT") (session-compiler-macros s))
    (install-conditionals s)
    (install-condition-macros s)
    s))

(defun cold-package-entry (s entry descriptors current initializers)
  ;; A compiler image can be entered repeatedly. Publish its registry
  ;; and run the load thunks only on the first entry.
  (let* ((pkg (world-package-library (session-world s)))
         (run (intern "%RUN" pkg)) (registry (intern "*REGISTRY*" pkg))
         (args (gensym)) (store (standard-name s "SETF")))
    (install-definition s
      `(,(standard-name s "DEFUN") ,run (&rest ,args)
         (declare (special ,registry))
         (if (,(intern "%READ-CELL" pkg) ',registry nil) nil
             (progn
               (,store ,registry (,(intern "%LOAD" pkg) ',descriptors))
               (,store ,(standard-name s "*PACKAGE*")
                       (,(standard-name s "FIND-PACKAGE") ,current))
               (,store ,(standard-name s "*GENSYM-COUNTER*") 0)
               (,store ,(standard-name s "*READ-EVAL*") t)
               ,@initializers))
         (,(standard-name s "APPLY") (function ,entry) ,args)) nil t)
    run))

(defun cold-objects (s stream)
  ;; Assign linkage slots at first reference. Process each definition
  ;; immediately while its lexical and compile-time environment is active.
  (let ((slots (make-hash-table :test #'equal))
        (names (make-array 8 :adjustable t :fill-pointer 0))
        (bodies (make-array 8 :adjustable t :fill-pointer 0))
        (initializers nil) (entry nil) (serial 0)
        (world (session-world s)))
    (labels ((private-name (prefix)
               ;; Keep compiler-owned identities independent of host GENSYM
               ;; activity. MAKE-SYMBOL still allocates a fresh identity.
               (make-symbol (format nil "~A~D" prefix (incf serial))))
             (slot (name)
               (or (gethash name slots)
                   (let ((base (if (consp name) (second name) name)))
                     (unless (member (symbol-home (session-world s) base)
                                     '("COMMON-LISP" "KEYWORD") :test #'equal)
                       (vector-push-extend nil bodies)
                       (setf (gethash name slots)
                             (cons name (vector-push-extend name names)))))))
             (primitive (name)
               (or (gethash name slots)
                   (let ((body (primitive-adapter s name)))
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
             (accept (form id)
               ;; The file driver consumes each action immediately.
               (setf (aref (session-actions s) (1- id)) nil)
               (cond ((eq (car form) (standard-name s "DEFUN")) (define form))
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
                                             defconstant declaim defpackage in-package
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
                    (process-source s stream)
                    (emit-generic-entries s)
                    ;; Discover function designators inside quoted lists
                    ;; before package initialization adds the CL exports.
                    (when (some (lambda (body)
                                  (and body (some (lambda (op)
                                                    (member (second op) '(:invoke :save-invoke :invoke-packet)))
                                                  (core-function-operations body))))
                                bodies)
                      (encode-literal-graph s)
                      (loop for sym across (session-symbol-pool s)
                            for binding = (library-binding s sym)
                            do (if binding (slot binding) (primitive sym))))
                    (setf entry (find-symbol "MAIN" (world-current world)))
                    (unless (gethash entry slots) (error "Missing MAIN definition"))
                    (when (or (position (standard-name s "*PACKAGE*") (session-symbol-pool s))
                              (position (standard-name s "*READ-EVAL*") (session-symbol-pool s))
                              (position (standard-name s "*GENSYM-COUNTER*") (session-symbol-pool s)))
                      (slot (library-binding s (standard-name s "FIND-PACKAGE"))))
                    (let ((current (world-current world)) (source s))
                      (unwind-protect
                           (dolist (library libraries)
                             (when (needed (car library))
                               (setf s (cold-library-session source)
                                     (session-on-action s) #'accept
                                     (world-current world) (car library))
                               (with-input-from-string (input (funcall (cdr library)))
                                 (process-source s input))
                               (when (eq (car library) (world-package-library world))
                                 (setf entry (cold-package-entry s entry (package-descriptors world)
                                                                 (public-package-name world current)
                                                                 (reverse initializers))
                                       initializers nil))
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
        (link-structures s bodies)
        (dotimes (i (length names))
          (setf (aref objects i)
                (coerce (emit-seed (aref bodies i) (1+ i) 1) 'simple-vector)
                (aref bodies i) nil))
        (values objects start names slots)))))

#+egcl
(defun cold-lambda (s stream)
  (let* ((world (session-world s)) (form (read-target world stream)))
    (unless (and (consp form) (eq (car form) 'lambda)
                 (eq stream (read-target world stream nil stream)))
      (error "Expected one lambda expression"))
    (let* ((definition (list* (standard-name s "DEFUN") 'main (cdr form)))
           (core (lower-seed s definition nil)))
      (values (vector (coerce (emit-seed core 1 1) 'simple-vector)) 0))))

(defun cold-unit-fields (s objects entry names slots &optional (start 0))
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
            do (identity-fields sym)
               (field (if binding (1+ (cdr binding)) 0)))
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
      (field 0) ; dynamic FORMAT only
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
    (unless *interactive-compiler*
      (setf *interactive-compiler* (cold-objects (cold-session) nil)))
    (return-from main (funcall *interactive-compiler* source package)))
  (let ((session (cold-session)))
    (with-input-from-string (input source)
      (if filep
          (multiple-value-bind (objects entry names slots) (cold-objects session input)
            (cold-unit-fields session objects entry names slots))
          (multiple-value-bind (objects entry) (cold-lambda session input)
            (let ((edges (encode-literal-graph session)))
              (values objects
                      (coerce (session-symbol-pool session) 'simple-vector)
                      (coerce (session-string-pool session) 'simple-vector)
                      (length (session-literal-roots session))
                      (coerce edges 'simple-vector)
                      entry)))))))
