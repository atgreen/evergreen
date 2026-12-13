;;; First cold entry. Reuse the running image's syntax identities.
(in-package #:egcl.xc)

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

(defun cold-session ()
  (let* ((world (%world)) (cl (find-package "CL"))
         (user (find-package "CL-USER")) (keywords (find-package "KEYWORD"))
         (cltl2 (find-package "EGCL-CLTL2")))
    (setf (gethash "CL" (world-packages world)) cl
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
            (world-number-package w) (private "EGCL-NUMBERS")
            (world-vector-package w) (private "EGCL-ARRAY")
            (world-hash-package w) (private "EGCL-HASH")
            (world-sequence-package w) (private "EGCL-SEQUENCE")
            (world-stream-package w) (private "EGCL-STREAMS")
            (world-condition-package w) (private "EGCL-CONDITIONS"))
      (import (intern "%WRITE-CDR" (world-package-library w)) (world-sequence-package w))
      ;; Destructuring checks in native expanders signal in the compiler.
      (setf (gethash (library-binding s 'error) (session-helpers s)) #'error)
      (install-condition-macros s)
      (seed-conditions s)
      (list (cons (world-number-package w) #'cold-number-source)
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
          (session-helper-installer s) #'install-cold-helper
          (gethash (library-binding s 'error) (session-helpers s)) #'error)
    (remhash 'format (session-compiler-macros s))
    (install-conditionals s)
    (install-condition-macros s)
    s))

(defun cold-objects (s stream)
  ;; Assign linkage slots at first reference. Process each definition
  ;; immediately while its lexical and compile-time environment is active.
  (let ((slots (make-hash-table :test #'equal))
        (names (make-array 8 :adjustable t :fill-pointer 0))
        (bodies (make-array 8 :adjustable t :fill-pointer 0))
        (initializers nil)
        (world (session-world s)))
    (labels ((slot (name)
               (or (gethash name slots)
                   (let ((base (if (consp name) (second name) name)))
                     (unless (member (symbol-home (session-world s) base)
                                     '("COMMON-LISP" "KEYWORD") :test #'equal)
                       (vector-push-extend nil bodies)
                       (setf (gethash name slots)
                             (cons name (vector-push-extend name names)))))))
             (needed (pkg)
               (some (lambda (name)
                       (eq pkg (symbol-package (if (consp name) (second name) name))))
                     names))
             (lift (compile-body)
               (let* ((name (gensym "LAMBDA")) (index (cdr (slot name))))
                 (setf (aref bodies index) (funcall compile-body name))
                 index))
             (define (form)
               (let* ((name (second form)) (index (cdr (slot name))))
                 (when (aref bodies index) (error "Duplicate definition ~S" name))
                 (setf (aref bodies index) (lower-seed s form #'slot :lift #'lift))
                 index))
             (initializer (body id)
               (declare (ignore id))
               (let ((name (gensym "INIT")))
                 (push (list name) initializers)
                 (list 'defun name nil body)))
             (accept (form id)
               (cond ((eq (car form) 'defun) (define form))
                     ((special-definition-p s (car form))
                      (when (cddr form)
                        (let* ((name (second form))
                               (store (list 'setf name (third form)))
                               (marker (gensym "UNBOUND"))
                               (read (intern "%READ-CELL" (world-package-library world))))
                          (define (initializer
                                   (if (eq (car form) 'defvar)
                                       `(if (eq (,read ',name ',marker) ',marker) ,store nil)
                                       store)
                                   id)))))
                     ((not (member (car form) '(defmacro define-compiler-macro deftype
                                                 defconstant declaim defpackage in-package
                                                 defsetf define-setf-expander define-modify-macro)))
                      (error "Unsupported cold load action ~S" (car form))))))
      (unwind-protect
           (progn (setf (session-on-action s) #'accept
                        (session-load-initializer s) #'initializer)
                  (let ((libraries (cold-libraries s)))
                    (process-source s stream)
                    (let ((current (world-current world)) (source s))
                      (unwind-protect
                           (dolist (library libraries)
                             (when (needed (car library))
                               (setf s (cold-library-session source)
                                     (session-on-action s) #'accept
                                     (world-current world) (car library))
                               (with-input-from-string (input (funcall (cdr library)))
                                 (process-source s input))
                               (when (eq (car library) (world-condition-package world))
                                 (emit-condition-constructors s))))
                        (setf (world-current world) current s source)))))
        (setf (session-on-action s) nil (session-load-initializer s) nil))
      (let* ((entry (find-symbol "MAIN" (world-current (session-world s))))
             (pair (gethash entry slots))
             (args (gensym "ARGS"))
             (start (cond ((null pair) (error "Missing MAIN definition"))
                          ((null initializers) (cdr pair))
                          (t (define `(defun ,(gensym "START") (&rest ,args)
                                        ,@(nreverse initializers)
                                        (apply (function ,entry) ,args))))))
             (objects (make-array (length names))))
        (dotimes (i (length names))
          (unless (aref bodies i) (error "Undefined function ~S" (aref names i))))
        (link-structures s bodies)
        (dotimes (i (length names))
          (setf (aref objects i)
                (coerce (emit-seed (aref bodies i) (1+ i) 1) 'simple-vector)))
        (values objects start)))))

(defun cold-lambda (s stream)
  (let* ((world (session-world s)) (form (read-target world stream)))
    (unless (and (consp form) (eq (car form) 'lambda)
                 (eq stream (read-target world stream nil stream)))
      (error "Expected one lambda expression"))
    (let* ((definition (list* 'defun 'main (cdr form)))
           (core (lower-seed s definition nil)))
      (values (vector (coerce (emit-seed core 1 1) 'simple-vector)) 0))))

(defun main (source &optional filep)
  (let ((session (cold-session)))
    (with-input-from-string (input source)
      (multiple-value-bind (objects entry)
          (if filep (cold-objects session input) (cold-lambda session input))
        ;; Discover nested symbols and strings before copying their pools.
        (let ((edges (encode-literal-graph session)))
          (values objects
                  (coerce (session-symbol-pool session) 'simple-vector)
                  (coerce (session-string-pool session) 'simple-vector)
                  (length (session-literal-roots session))
                  (coerce edges 'simple-vector)
                  entry))))))
