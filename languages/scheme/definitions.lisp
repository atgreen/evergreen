;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defun keyword-at (node word)
  (at node (introduced (identifier word) nil)))

(defun call-at (node fn &rest args)
  (at node (cons (at node fn) args)))

(defun value-definitions (node spec initializer)
  ;; The consumer uses the same parameter binder as lambda, including
  ;; the arity check, dotted arguments and the single rest-name form.
  ;; Store its result once, then initialize each definition from it.
  (let* ((params (syntax-value spec))
         (tail (if (name-p params) spec (last-tail params)))
         (names (append (loop for xs = params then (cdr xs) while (consp xs) collect (car xs))
                        (when tail (list tail))))
         (group (at spec (gensym "VALUES")))
         (producer (at node (list (keyword-at node "lambda") (at node nil) initializer)))
         (consumer (at node (list (keyword-at node "lambda") spec
                                  (apply #'call-at node #'vector names)))))
    (cons (at node (list (keyword-at node "define") group
                         (call-at node #'call-with-values producer consumer)))
          (loop for name in names for index from 0 collect
            (at node (list (keyword-at node "define") name
                           (call-at node #'svref group (at node index))))))))

(defstruct (record-descriptor (:constructor record-descriptor (name))) name)
(defstruct (record-instance (:constructor record-instance (type slots))) type slots)

(defun record-factory (name inputs mutable)
  ;; The descriptor is fresh on every execution of the definition,
  ;; even if a single compiled local definition is re-entered.
  (lambda ()
    (let ((type (record-descriptor name)))
      (labels ((create (&rest args)
                 (unless (= (length args) (length inputs)) (error "wrong record constructor arity"))
                 (let ((slots (make-array (length mutable) :initial-element +unspecified+)))
                   (loop for index in inputs for value in args do (setf (svref slots index) value))
                   (record-instance type slots)))
               (matches (x)
                 (and (record-instance-p x) (eq type (record-instance-type x))))
               (slots (x)
                 (unless (matches x) (error "expected a ~A record" name))
                 (record-instance-slots x))
               (accessors (index writable)
                 (cons (lambda (x) (svref (slots x) index))
                       (when writable
                         (list (lambda (x value)
                                 (setf (svref (slots x) index) value)
                                 +unspecified+))))))
        (apply #'scheme-values type #'create (lambda (x) (boolean-value (matches x)))
               (loop for writable in mutable for i from 0 append (accessors i writable)))))))

(defun record-definitions (node args)
  (unless (>= (length args) 3) (fail node "incomplete record definition"))
  (destructuring-bind (type constructor predicate &rest fields) args
    (let* ((signature (proper-items constructor))
           (specs (loop for field in fields for spec = (proper-items field)
                        do (unless (<= 2 (length spec) 3) (fail field "invalid field"))
                        collect spec))
           (names (loop for spec in specs collect (variable-name (car spec))))
           (inputs (loop for arg in (cdr signature)
                         collect (or (position (variable-name arg) names)
                                     (fail arg "unknown constructor field"))))
           (outputs (list* type (car signature) predicate
                           (loop for spec in specs append (cdr spec)))))
      (unless signature (fail constructor "missing record constructor"))
      (unless (and (= (length names) (length (remove-duplicates names)))
                   (= (length inputs) (length (remove-duplicates inputs))))
        (fail node "duplicate field in record definition"))
      (value-definitions node (at node outputs)
        (call-at node (record-factory (symbol-name (variable-name type)) inputs
                                      (mapcar #'cddr specs)))))))
