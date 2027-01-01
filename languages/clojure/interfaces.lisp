;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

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
             (sig (cons (symbol-name (identifier (first parts))) (1+ (length params)))))
        (unless (= 2 (length parts)) (fail method "expected a name and parameters"))
        (dolist (p params) (identifier p))
        (when (member sig (protocol-signatures protocol) :test #'equal)
          (fail method "duplicate interface signature"))
        (push sig (protocol-signatures protocol))))
    (setf (native-class-declaration class) protocol
          (gethash key *vars*) (list class key))
    (remhash key *macros*)
    class))

(defun dot-method (node name arity)
  (let ((sig (cons name (1+ arity))))
    (lambda (self &rest args)
      (let* ((class (value-class self))
             (method (loop for entry in (and class (native-class-direct class))
                           thereis (assoc sig (cdr entry) :test #'equal))))
        (cond (method (apply (cdr method) self args))
              ((and class
                    (loop for interface in (native-class-interfaces class)
                          for declaration = (native-class-declaration interface)
                          thereis (and declaration
                                       (member sig (protocol-signatures declaration) :test #'equal))))
               (error 'unsupported-operation :message name :cause nil))
              (t (unavailable-host node)))))))

(defun compile-dot (node name receiver args)
  (unless receiver (fail node "method requires a receiver"))
  (apply #'result :invoke (literal (dot-method node name (length args)))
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
