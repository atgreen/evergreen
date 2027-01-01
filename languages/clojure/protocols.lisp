;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Signatures are (method-name . argument-count) pairs. Each extension
;; maps one native class to its compiled methods. Dispatch reads one
;; immutable snapshot so a later extension also reaches existing callers.
(defstruct protocol name signatures extensions interface overloads)

(defun register-interface (class protocol)
  ;; Declarations on the type itself and reify add interfaces.
  ;; extend-type changes method lookup only.
  (when (protocol-interface protocol)
    (push (protocol-interface protocol) (native-class-interfaces class))))

(defparameter *object-protocol* (make-protocol :name "Object" :signatures '(("toString" . 1))))
(defparameter *seqable-protocol* (make-protocol :name "Seqable" :signatures '(("seq" . 1))))
(defparameter *closeable-protocol* (make-protocol :name "Closeable" :signatures '(("close" . 1))))

(defun direct-implementation (protocol class)
  (and class (assoc protocol (native-class-direct class))))

(defun implementation (protocol class)
  (let ((entries (protocol-extensions protocol)))
    (if (null class) (assoc nil entries)
        (loop for key = class then (native-class-parent key)
              while key thereis (or (direct-implementation protocol key) (assoc key entries))))))

(defun method-function (protocol name &optional metadata-key)
  (lambda (&rest args)
    (let* ((signature (cons name (length args)))
           (class (value-class (first args)))
           (methods (cdr (implementation protocol class)))
           (override (and metadata-key (not (direct-implementation protocol class))
                          (lookup (metadata (first args)) metadata-key)))
           (fn (if (and override (not (eq override :false)))
                   (call-target override)
                   (cdr (assoc signature methods :test #'equal)))))
      (unless (member signature (protocol-signatures protocol) :test #'equal)
        (error "wrong argument count for ~A" name))
      (unless fn
        (error "no implementation of ~A/~A for ~A"
               (protocol-name protocol) name (if class (native-class-name class) "nil")))
      (apply fn args))))

(defun reified-seqable-p (object)
  (direct-implementation *seqable-protocol* (reified-class object)))

(defun reified-seq (object)
  (funcall (method-function *seqable-protocol* "seq") object))

(defun method-parts (node)
  (let ((parts (form-value node)))
    (unless (and (consp parts) (cdr parts)) (fail node "expected a method declaration"))
    parts))

(defun method-signature (name header)
  (let ((params (bindings header)))
    (unless params (fail header "protocol method requires a receiver"))
    (when (find (clojure-name "&") params :key #'form-value)
      (fail header "protocol methods require fixed arities"))
    (cons name (length params))))

(defun install-protocol (node args)
  (unless args (fail node "missing protocol name"))
  (let* ((symbol (identifier (pop args))) (name (symbol-name symbol))
         (protocol (make-protocol :name name)) (methods nil) (via-metadata nil)
         (doc (when (and args (stringp (form-value (car args)))) (form-value (pop args)))))
    (when (and args (eq (form-value (first args)) (keyword-name "extend-via-metadata")))
      (unless (cdr args) (fail node "missing :extend-via-metadata value"))
      (setf via-metadata (eq :true (form-value (second args)))
            args (cddr args)))
    (dolist (declaration args)
      (let* ((parts (method-parts declaration))
             (method (symbol-name (identifier (car parts))))
             (headers (cdr parts))
             (last (form-value (car (last headers)))))
        (when (stringp last) (setf headers (butlast headers)))
        (unless headers (fail declaration "missing method parameters"))
        (when (assoc method methods :test #'equal) (fail declaration "duplicate protocol method"))
        (push (cons method (when (stringp last) last)) methods)
        (dolist (header headers)
          (let ((sig (method-signature method header)))
            (when (member sig (protocol-signatures protocol) :test #'equal)
              (fail header "duplicate method arity"))
            (push sig (protocol-signatures protocol))))))
    (setf (protocol-interface protocol)
          (native-class (concatenate 'string (substitute #\_ #\- *namespace*) "." name) nil))
    (publish-name name protocol doc)
    (loop for (method . description) in methods
          for key = (when via-metadata (clojure-name (qualify method)))
          do (publish-name method (method-function protocol method key) description))
    symbol))

(defun compile-method-body (params body class runtime)
  ;; Direct methods recur without their receiver. External extensions
  ;; are ordinary functions whose first argument is the receiver.
  (flet ((generate ()
           (dolist (key (and class (native-class-keys class)))
             (let ((binding (cons (clojure-name (symbol-name key))
                                  (result :invoke (literal #'instance-slot) 0 (literal key)))))
               (push binding (builder-locals *body*))
               (when (member key (native-class-mutable class)) (push binding *mutable-fields*))))
           (if (or class (member runtime '(:reify :proxy)))
               (progn
                 (bind-pattern (car params) 0)
                 (loop-body body (loop for i from 1 below (length params) collect i) (cdr params)))
               (loop-body body (loop for i below (length params) collect i) params))))
    (if runtime
        (field-closure (length params) #'generate)
        (let ((*mutable-fields* nil))
          (compile-body (length params) #'generate)))))

(defun compile-methods (protocol nodes owner runtime)
  (let ((methods nil))
    (dolist (node nodes)
      (let* ((parts (method-parts node)) (name (symbol-name (identifier (car parts))))
             (clauses (if (vector-form-p (form-value (second parts)))
                          (list (cdr parts)) (mapcar #'form-value (cdr parts)))))
        (dolist (clause clauses)
          (unless (consp clause) (fail node "invalid method body"))
          (let* ((params (car clause))
                 (header (if (eq runtime :proxy)
                             (let ((where (form-location params)))
                               (form (vector-form (cons (form (clojure-name "this") where)
                                                        (bindings params))) where))
                             params))
                 (sig (method-signature name header)))
            (unless (member sig (protocol-signatures protocol) :test #'equal)
              (fail header "no matching signature for ~A in ~A" name (protocol-name protocol)))
            (when (protocol-overloads protocol)
              (setf sig (interface-method-key protocol sig header)))
            (when (assoc sig methods :test #'equal) (fail header "duplicate implementation"))
            (push (cons sig (compile-method-body (bindings header) (cdr clause) owner runtime))
                  methods)))))
    methods))

(defun protocol-at (node &optional direct)
  (let ((value (var-value (var-cell node))))
    (cond ((protocol-p value) value)
          ((and direct (native-class-p value) (native-class-declaration value)))
          (t (fail node "expected a protocol")))))

(defun reified-method (index)
  (lambda (self &rest args)
    (let ((object (if (reified-p self) self (exception-proxy self))))
      (apply (svref (reified-functions object) index) self args))))

(defun compile-reify (groups)
  ;; Each source site owns one descriptor. Its methods select a closure
  ;; from the receiver, so the protocol never retains captured locals.
  (let ((class (native-class "reify" (builtin-class "Object")))
        (functions nil) (index 0))
    (loop while groups for header = (pop groups)
          for name = (symbol-name (identifier header))
          for protocol = (cond ((equal name "Object") *object-protocol*)
                               ((equal name "clojure.lang.Seqable") *seqable-protocol*)
                               ((equal name "java.io.Closeable") *closeable-protocol*)
                               (t (protocol-at header t)))
          for nodes = (loop while (and groups (consp (form-value (car groups)))) collect (pop groups))
          for methods = (compile-methods protocol nodes nil :reify)
          do (when (assoc protocol (native-class-direct class)) (fail header "duplicate protocol"))
             (register-interface class protocol)
             (push (cons protocol
                         (loop for (signature . fn) in methods
                               do (push fn functions)
                               collect (cons signature (reified-method index))
                               do (incf index)))
                   (native-class-direct class)))
    (apply #'result :invoke
           (literal (lambda (&rest methods) (reified class (coerce methods 'simple-vector))))
           (nreverse functions))))

(defun class-at (node)
  (when (form-value node)
    (let ((value (var-value (var-cell node))))
      (unless (native-class-p value) (fail node "expected a type or nil"))
      value)))

(defun publish-methods (protocol class methods)
  (setf (protocol-extensions protocol)
        (acons class methods (remove class (protocol-extensions protocol) :key #'car)))
  nil)

(defun method-installer (protocol class signatures)
  (lambda (&rest functions)
    (publish-methods protocol class (mapcar #'cons signatures functions))))

(defun extend-groups (fixed groups by-protocol &key owner runtime)
  ;; Compile every group before publishing any of them. A bad method
  ;; must not replace a working implementation in a running REPL.
  (let ((pending nil) (answer (when runtime (literal nil))))
    (loop while groups for header = (pop groups)
          for protocol = (if by-protocol fixed (protocol-at header owner))
          for class = (if by-protocol (class-at header) fixed)
          for methods = (loop while (and groups (consp (form-value (car groups))))
                              collect (pop groups))
          do (push (list protocol class (compile-methods protocol methods owner runtime)) pending))
    (loop for (protocol class methods) in (nreverse pending) do
      ;; An extension inside a function takes effect only when executed.
      ;; Each call supplies fresh closures with that invocation's locals.
      (cond (owner (register-interface owner protocol)
                   (push (cons protocol methods) (native-class-direct owner)))
            (runtime
             (setf answer
                   (apply #'result :invoke
                          (literal (method-installer protocol class (mapcar #'car methods)))
                          (mapcar #'cdr methods))))
            (t (publish-methods protocol class methods))))
    answer))

(defun protocol-procedures (bind)
  (funcall bind "satisfies?" (lambda (p x) (if (implementation p (value-class x)) :true :false)))
  (funcall bind "extends?" (lambda (p class)
                             (if (or (direct-implementation p class)
                                     (assoc class (protocol-extensions p))) :true :false))))
