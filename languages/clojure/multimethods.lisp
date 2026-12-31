;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct (multi-fn (:constructor multi-fn (name dispatch default hierarchy)))
  name dispatch default hierarchy
  (methods (map-literal)) (preferences (map-literal))
  (lock (egcl-thread:make-mutex :name "egclj multimethod")))

(defun expand-defmulti (name &rest args)
  (unless (name-p name) (error "defmulti requires a symbol"))
  (let ((tags (metadata name)) (default (keyword-name "default")) (hierarchy nil))
    (when (stringp (first args))
      (setf tags (put tags (keyword-name "doc") (pop args))))
    (when (and (pmap-p (first args)) (not (pmap-set-p (first args))))
      (each-entry (pop args) (lambda (k v) (setf tags (put tags k v)))))
    (unless args (error "defmulti requires a dispatch function"))
    (let ((dispatch (pop args)))
      (loop while args for key = (pop args) do
        (unless args (error "missing defmulti option value"))
        (cond ((eq key (keyword-name "default")) (setf default (pop args)))
              ((eq key (keyword-name "hierarchy")) (setf hierarchy (pop args)))
              (t (error "unknown defmulti option"))))
      ;; Re-evaluating a definition preserves installed methods and does
      ;; not evaluate the dispatch expression a second time.
      (macro-call "evergreen/ensure-multi" (macro-call "def" (with-meta name tags))
                  (macro-call "fn*" (make-vec)
                              (macro-call "evergreen/new-multi" (symbol-name name)
                                          dispatch default hierarchy))))))

(defun ensure-multi (cell create)
  (egcl-thread:with-mutex ((ref-options-root-lock (var-options cell)))
    (unless (multi-fn-p (car cell))
      (update-root cell (funcall create))
      cell)))

(defun expand-defmethod (name dispatch &rest body)
  (unless body (error "defmethod requires a method body"))
  (macro-call "evergreen/add-method" name dispatch (apply #'macro-call "fn*" body)))

(defun multi-hierarchy (mf)
  (let ((ref (multi-fn-hierarchy mf)))
    (if ref (dereference ref) *global-hierarchy*)))

(defun preferred-p (h preferences x y)
  ;; A preference on a parent also applies to children on either side.
  (flet ((family (tag)
           (cons tag (collect-items (hierarchy-relations h "ancestors" tag)))))
    (let ((right (family y)))
      (loop for tag in (family x) for preferred = (lookup preferences tag)
            thereis (and preferred (some (lambda (r) (has-entry preferred r)) right))))))

(defun select-method (mf dispatch)
  (let ((h (multi-hierarchy mf)) methods preferences)
    ;; Read one immutable snapshot. User methods can safely modify the
    ;; multimethod during invocation without holding this lock.
    (egcl-thread:with-mutex ((multi-fn-lock mf))
      (setf methods (multi-fn-methods mf) preferences (multi-fn-preferences mf)))
    (or (lookup methods dispatch)
        (let ((matches nil))
          (each-entry methods
            (lambda (key fn)
              (when (derives-p h dispatch key) (push (cons key fn) matches))))
          (when matches
            (dolist (candidate matches)
              (when (loop for other in matches
                          always (or (eq candidate other)
                                     (derives-p h (car candidate) (car other))
                                     (preferred-p h preferences (car candidate) (car other))))
                (return-from select-method (cdr candidate))))
            (error "multiple methods match in multimethod ~A" (multi-fn-name mf))))
        (lookup methods (multi-fn-default mf)))))

(defun multi-call (mf)
  (lambda (&rest args)
    (let* ((value (apply (call-target (multi-fn-dispatch mf)) args))
           (fn (select-method mf value)))
      (unless fn (error "no method in multimethod ~A for dispatch value ~A"
                        (multi-fn-name mf) (str value)))
      (apply (call-target fn) args))))

(defun add-multi-method (mf key fn)
  (egcl-thread:with-mutex ((multi-fn-lock mf))
    (setf (multi-fn-methods mf) (map-put (multi-fn-methods mf) key fn)))
  mf)

(defun remove-multi-method (mf key)
  (egcl-thread:with-mutex ((multi-fn-lock mf))
    (setf (multi-fn-methods mf) (without-key (multi-fn-methods mf) key)))
  mf)

(defun clear-multi-methods (mf)
  (egcl-thread:with-mutex ((multi-fn-lock mf))
    (setf (multi-fn-methods mf) (map-literal)
          (multi-fn-preferences mf) (map-literal)))
  mf)

(defun prefer-method (mf x y)
  (let ((h (multi-hierarchy mf)))
    (egcl-thread:with-mutex ((multi-fn-lock mf))
      (let ((preferences (multi-fn-preferences mf)))
        (when (preferred-p h preferences y x)
          (error "conflicting preferences in multimethod ~A" (multi-fn-name mf)))
        (setf (multi-fn-preferences mf) (hierarchy-link preferences x (set-literal y))))))
  mf)

(defun multimethod-procedures (bind table)
  (funcall bind "get-method" #'select-method)
  (funcall bind "methods" #'multi-fn-methods)
  (funcall bind "prefers" #'multi-fn-preferences)
  (funcall bind "prefer-method" #'prefer-method)
  (funcall bind "remove-method" #'remove-multi-method)
  (funcall bind "remove-all-methods" #'clear-multi-methods)
  (flet ((helper (name fn) (setf (gethash name table) (list fn name))))
    (helper "evergreen/new-multi" #'multi-fn)
    (helper "evergreen/ensure-multi" #'ensure-multi)
    (helper "evergreen/add-method" #'add-multi-method)))
