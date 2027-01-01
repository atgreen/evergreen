;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defvar *dynamic-bindings* nil)
(defvar *assert-var* (list :true "clojure.core/*assert*"
                          (map-literal (keyword-name "dynamic") :true)))
(defvar *math-context-var* (list nil "clojure.core/*math-context*"
                                (map-literal (keyword-name "dynamic") :true)))

(defun dynamic-binding (cell value)
  ;; Workers inherit the binding for reads. Only its owner may write it.
  (list cell (egcl-thread:current-thread) value))

(defun metadata-map (node)
  (let ((x (form-value node)))
    (cond ((keyword-value-p x)
           (map-literal x :true))
          ((or (name-p x) (stringp x)) (map-literal (keyword-name "tag") x))
          ((and (map-form-p x) (not (map-form-set-p x))) (quoted-data node))
          (t (fail node "expected a metadata map, tag or keyword")))))

(defun annotate (metadata target)
  (let ((combined (form-metadata target)))
    (each-entry (metadata-map metadata) (lambda (k v) (setf combined (put combined k v))))
    (setf (form-metadata target) combined))
  target)

(defun dynamic-var-p (cell)
  (let ((pending (assoc cell *pending-definitions*)))
    (eq :true (lookup (if pending (cdr pending) (third cell)) (keyword-name "dynamic")))))

(defun var-value (cell)
  (let ((binding (assoc cell *dynamic-bindings*)))
    (if binding (third binding) (car cell))))

;; A definition replaces the metadata on its cell. Keep the lock and
;; reference options tied to the cell across those redefinitions.
(defvar *var-options* (make-hash-table :test 'eq :weakness :key))
(defvar *var-options-lock* (egcl-thread:make-mutex))

(defun var-options (cell)
  (unless (consp cell) (error "expected a Var"))
  (egcl-thread:with-mutex (*var-options-lock*)
    (or (gethash cell *var-options*)
        (setf (gethash cell *var-options*)
              (make-ref-options :root-lock (egcl-thread:make-mutex :recursive t))))))

(defun update-root (cell value &optional (args nil alter))
  (let ((options (var-options cell)))
    ;; Serialize the entire computation. A root updater may have effects.
    (egcl-thread:with-mutex ((ref-options-root-lock options))
      (let* ((old (car cell))
             (new (if alter (apply (call-target value) old args) value)))
        (validate-state (ref-options-validator options) new)
        (setf (car cell) new)
        (notify-watches cell old new)
        new))))

(defun set-var-value (cell value)
  (let ((binding (assoc cell *dynamic-bindings*)))
    (unless binding (error "cannot change a Var root with set!"))
    (unless (eq (second binding) (egcl-thread:current-thread))
      (error "cannot set a Var bound by another thread"))
    (validate-state (get-validator cell) value)
    (setf (third binding) value)))

(defun assertions-enabled-p ()
  (not (member (var-value *assert-var*) '(nil :false))))

(defun read-var (node)
  (let* ((name (symbol-name (identifier node)))
         (field (gethash name *numeric-fields*)))
    (when (and field (equal name (resolve-name name)) (not (find-var-cell name)))
      (return-from read-var
        (if (floatp field) (result :invoke (literal #'box-float) (literal field))
            (literal field)))))
  (let ((cell (var-cell node)))
    (check-visibility node cell)
    (if (dynamic-var-p cell)
        (result :invoke (literal #'var-value) (literal cell))
        (result :car (literal cell)))))

(defun with-bindings (body &rest args)
  (let ((*dynamic-bindings* *dynamic-bindings*))
    (loop for (var value) on args by #'cddr do
      (unless (dynamic-var-p var) (error "cannot bind non-dynamic Var ~A" (second var)))
      (validate-state (get-validator var) value)
      (push (dynamic-binding var value) *dynamic-bindings*))
    (funcall body)))

(defun with-redefs-fn (replacements body)
  ;; Snapshot every root before the first write. A thread-local binding
  ;; can hide the root and must never become the restored value.
  (let ((saved nil))
    (when replacements
      (unless (and (pmap-p replacements) (not (pmap-set-p replacements)))
        (error "with-redefs-fn expects a map of Vars"))
      (each-entry replacements
        (lambda (cell value)
          (declare (ignore value))
          (unless (consp cell) (error "expected a Var"))
          (push (cons cell (car cell)) saved))))
    (unwind-protect
         (progn
           (when replacements (each-entry replacements #'update-root))
           (funcall (call-target body)))
      (dolist (entry saved) (update-root (car entry) (cdr entry))))))

(defun bound-function (fn)
  ;; Save the visible value of each Var, not its mutable binding cell.
  ;; with-bindings installs fresh cells owned by the invoking thread.
  (let ((saved nil) (seen nil))
    (dolist (binding *dynamic-bindings*)
      (let ((var (first binding)))
        (unless (member var seen)
          (push var seen)
          (push (third binding) saved)
          (push var saved))))
    (labels ((spread (args)
               (apply #'with-bindings (lambda () (seq-apply fn args)) saved))
             (direct (&rest args)
               (apply #'with-bindings (lambda () (apply (call-target fn) args)) saved)))
      (register-variadic #'direct 0 nil #'spread))))

(defun compile-binding (node args)
  (let ((pairs (bindings (first args))))
    (unless (evenp (length pairs)) (fail node "expected Var and value pairs"))
    ;; All right-hand sides run before installing any temporary bindings.
    (let ((values (loop for (name value) on pairs by #'cddr
                        append (list (literal (var-cell name)) (expression value)))))
      (apply #'result :invoke (literal #'with-bindings)
             (field-closure 0 (lambda () (body-forms (rest args) nil))) values))))

(defun compile-var (node args)
  (unless (= (length args) 1) (fail node "expected one Var name"))
  (literal (var-cell (car args))))

(defun dereference (x &rest options)
  (when (and options (or (not (completion-p x)) (/= (length options) 2)))
    (error "timed deref expects a future or promise, milliseconds and a default"))
  (cond ((reduced-p x) (reduced-value x))
        ((consp x) (var-value x))
        ((agent-p x) (agent-read x))
        ((tx-ref-p x) (ref-read x))
        ((volatile-ref-p x) (volatile-read x))
        ((atomic-ref-p x) (car (atomic-ref-cell x)))
        ((delayed-p x) (force-delay x))
        ((completion-p x) (apply #'wait-result x options))
        (t (error "expected a reference"))))

(defun vars-bound (cells thread-only)
  (dolist (cell cells :true)
    (unless (consp cell) (error "expected a Var"))
    (unless (or (assoc cell *dynamic-bindings*)
                (and (not thread-only) (not (unbound-root-p (car cell)))))
      (return :false))))

(defun run-metadata-test (x)
  (let ((test (lookup (metadata x) (keyword-name "test"))))
    (if (member test '(nil :false))
        (keyword-name "no-test")
        (progn (funcall (call-target test)) (keyword-name "ok")))))

(defun var-procedures (bind)
  (funcall bind "test" #'run-metadata-test)
  (funcall bind "bound-fn*" #'bound-function)
  (funcall bind "with-redefs-fn" #'with-redefs-fn)
  (funcall bind "bound?" (lambda (&rest cells) (vars-bound cells nil)))
  (funcall bind "thread-bound?" (lambda (&rest cells) (vars-bound cells t)))
  (funcall bind "var-get" (lambda (cell)
                            (unless (consp cell) (error "expected a Var"))
                            (var-value cell)))
  (funcall bind "alter-var-root" (lambda (cell fn &rest args) (update-root cell fn args)))
  (funcall bind "var-set" #'set-var-value)
  (funcall bind "var?" (lambda (x) (if (consp x) :true :false)))
  (funcall bind "deref" #'dereference)
  (funcall bind "meta" #'metadata)
  (funcall bind "with-meta" #'with-meta)
  (funcall bind "vary-meta" (lambda (x fn &rest args)
                              (with-meta x (apply (call-target fn) (metadata x) args)))))
