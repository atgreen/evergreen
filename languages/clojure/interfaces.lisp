;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun parameter-tag (node)
  (let ((tag (lookup (form-metadata node) (keyword-name "tag"))))
    (if (name-p tag) (symbol-name tag) tag)))

(defun interface-parameter-type (node)
  (let ((tag (parameter-tag node)))
    (cond ((equal tag "long") :long)
          ((equal tag "double") :double)
          ((or (null tag) (member tag '("Object" "java.lang.Object") :test #'equal)) :object)
          (t (fail node "unsupported native interface type ~A" tag)))))

(defun method-binding (name)
  ;; A captured local has a new slot in the closure, but still denotes
  ;; its original binding. Stop at an actual parameter or local that
  ;; shadows it. Merely inspecting a name must not capture it.
  (loop for body = *body* then (evergreen.core::builder-parent body) while body
        for local = (assoc name (builder-locals body))
        when (and local (not (rassoc (cdr local) (evergreen.core::builder-captures body))))
          return local))

(defun method-argument-type (node)
  ;; At a dot call, (long 1) and (num 1) carry the same numeric value
  ;; but select different methods. Track the actual lexical binding.
  (let ((x (form-value node)))
    (cond ((typep x '(signed-byte 64)) :long)
          ((floatp x) :double)
          ((name-p x)
           (or (cdr (assoc (method-binding x) *method-argument-types*)) :object))
          ((and (consp x) (not (method-binding (form-value (car x)))))
           (let ((op (operator-name x)))
             (cond ((member op '("long" "int") :test #'equal) :long)
                   ((member op '("double" "float") :test #'equal) :double)
                   ((and (member op '("inc" "dec" "+" "-" "*") :test #'equal)
                         (<= 1 (length (cdr x)) 2))
                    (let ((types (mapcar #'method-argument-type (cdr x))))
                      (cond ((member :double types) :double)
                            ((member :object types) :object)
                            (t :long))))
                   (t :object))))
          (t :object))))

(defun interface-method-key (protocol signature header)
  (let* ((choices (cdr (assoc signature (protocol-overloads protocol) :test #'equal)))
         (params (cdr (bindings header)))
         (types (mapcar #'interface-parameter-type params)))
    (cond ((notany #'parameter-tag params)
           (when (cdr choices) (fail header "overloaded method needs parameter type hints"))
           (cons signature (first choices)))
          ((member types choices :test #'equal) (cons signature types))
          (t (fail header "no matching parameter types for ~A" (car signature))))))

;; An interface declares methods on the receiver. Unlike defprotocol,
;; it does not intern free functions for the method names.
(defun install-interface (node args)
  (unless args (fail node "expected an interface name"))
  (let* ((name (symbol-name (identifier (pop args))))
         (key (qualify name))
         (class (native-class (concatenate 'string (substitute #\_ #\- *namespace*) "." name) nil))
         (protocol (make-protocol :name name :interface class)))
    (when (find #\/ name) (fail node "expected unqualified interface name"))
    (dolist (method args)
      (let* ((parts (method-parts method))
             (params (bindings (second parts)))
             (sig (cons (symbol-name (identifier (first parts))) (1+ (length params))))
             (types (mapcar #'interface-parameter-type params))
             (entry (assoc sig (protocol-overloads protocol) :test #'equal)))
        (unless (= 2 (length parts)) (fail method "expected a name and parameters"))
        (dolist (p params) (identifier p))
        (unless entry
          (setf entry (list sig))
          (push entry (protocol-overloads protocol))
          (push sig (protocol-signatures protocol)))
        (when (member types (cdr entry) :test #'equal)
          (fail method "duplicate interface signature"))
        (push types (cdr entry))))
    (setf (native-class-declaration class) protocol
          (gethash key *vars*) (list class key))
    (remhash key *macros*)
    class))

(defun select-interface-types (choices actual)
  (if (null (cdr choices)) (car choices)
      (let ((best nil) (score -1))
        (dolist (types choices best)
          (when (every (lambda (type kind) (or (eq type :object) (eq type kind))) types actual)
            (let ((matches (count-if-not (lambda (type) (eq type :object)) types)))
              (cond ((> matches score) (setf score matches best types))
                    ((= matches score) (setf best nil)))))))))

(defun interface-argument (type x)
  (ecase type
    (:object x)
    (:long (checked-integer x -9223372036854775808 9223372036854775807))
    (:double (as-double (require-number x)))))

(defun dot-method (node name actual)
  (let ((sig (cons name (1+ (length actual)))))
    (lambda (self &rest args)
      (let* ((class (value-class self))
             (method
               (loop for (protocol . methods) in (and class (native-class-direct class))
                     for entry = (assoc sig (protocol-overloads protocol) :test #'equal)
                     for key = (if entry (cons sig (select-interface-types (cdr entry) actual)) sig)
                     thereis (assoc key methods :test #'equal))))
        (cond (method (apply (cdr method) self
                             (if (consp (caar method))
                                 (mapcar #'interface-argument (cdar method) args)
                                 args)))
              ((and class
                    (loop for interface in (native-class-interfaces class)
                          for declaration = (native-class-declaration interface)
                          thereis (and declaration
                                       (member sig (protocol-signatures declaration) :test #'equal))))
               (error 'unsupported-operation :message name :cause nil))
              (t (unavailable-host node)))))))

(defun compile-dot (node name receiver args)
  (unless receiver (fail node "method requires a receiver"))
  (apply #'result :invoke (literal (dot-method node name (mapcar #'method-argument-type args)))
         (expression receiver) (mapcar #'expression args)))

(defun proxy-constructor (class)
  (let* ((base (native-class-parent class))
         (type (cond ((eq base (builtin-class "Exception")) 'checked-exception)
                     ((eq base (builtin-class "RuntimeException")) 'runtime-exception))))
    (lambda (args &rest functions)
      (let ((object (reified class (coerce functions 'simple-vector))))
        (cond (type (apply (exception-constructor type object) (collect-items args)))
              ((as-seq args) (error "Object constructor takes no arguments"))
              (t object))))))

(defun compile-proxy (node args)
  (unless (cdr args) (fail node "expected classes and constructor arguments"))
  (let* ((types (mapcar #'class-at (bindings (first args))))
         (base (if (member (first types) (mapcar #'builtin-class '("Object" "Exception" "RuntimeException")))
                   (pop types) (builtin-class "Object")))
         (class (native-class "proxy" base))
         (protocol (make-protocol :name "proxy" :signatures (copy-list (protocol-signatures *object-protocol*))))
         (init (progn (bindings (second args)) (expression (second args)))))
    (dolist (type types)
      (unless (and type (native-class-declaration type)) (fail node "expected a native interface"))
      (when (member type (native-class-interfaces class)) (fail node "duplicate interface"))
      (push type (native-class-interfaces class))
      (dolist (sig (protocol-signatures (native-class-declaration type)))
        (pushnew sig (protocol-signatures protocol) :test #'equal)))
    ;; Methods share a class across calls, but each object owns its
    ;; closures. Missing methods fail only when the caller invokes them.
    (let ((methods (compile-methods protocol (cddr args) nil :proxy)))
      (loop for (signature . fn) in methods for index from 0
            for owner = (if (equal (car signature) "toString") *object-protocol* protocol)
            do (push (list owner (cons signature (reified-method index)))
                     (native-class-direct class)))
      (apply #'result :invoke (literal (proxy-constructor class)) init (mapcar #'cdr methods)))))
