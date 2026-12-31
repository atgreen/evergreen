;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun keyword-value-p (x)
  (and (symbolp x) (eq (symbol-package x) (find-package :evergreen.clojure.keywords))))

(defun callable-p (x)
  (or (functionp x) (editable-p x) (consp x) (keyword-value-p x) (name-p x) (pvec-p x)
      (and (pmap-p x) (not (pmap-record x)))))

(defun call-target (x)
  ;; Native functions stay on the ordinary Core call path. Resolve Vars
  ;; at invocation time so that a saved Var sees later redefinitions.
  (cond ((functionp x) x)
        ((consp x) (lambda (&rest args) (apply (call-target (var-value x)) args)))
        ((or (keyword-value-p x) (name-p x))
         (lambda (collection &optional default) (lookup collection x default)))
        ((editable-p x)
         (if (pvec-p (transient-value x))
             (lambda (index) (vec-nth (transient-value x) (vector-index index)))
             (lambda (key &optional default) (lookup x key default))))
        ((pvec-p x) (lambda (index) (vec-nth x (vector-index index))))
        ((and (pmap-p x) (not (pmap-record x)))
         (if (pmap-set-p x) (lambda (key) (lookup x key))
             (lambda (key &optional default) (lookup x key default))))
        (t (error "value is not callable"))))

(defun emit-call (homes)
  ;; The operator and arguments have already been evaluated once.
  ;; A native function is called as it is. Only a Var, keyword, symbol or
  ;; collection in operator position asks CALL-TARGET for a function. The
  ;; two calls are separate so that neither result crosses a join, which
  ;; T2 cannot always lower.
  (let ((fn (car homes)) (dst (home)) (other (gensym)) (done (gensym)))
    (emit :branch-nil (result :tag-test fn (literal t) :function) other)
    (apply #'emit :invoke dst fn (cdr homes))
    (emit :jump done)
    (emit :label other)
    (apply #'emit :invoke dst (result :invoke (literal #'call-target) fn) (cdr homes))
    (emit :label done)
    dst))

(defun callable-procedures (bind)
  (funcall bind "ifn?" (lambda (x) (if (callable-p x) :true :false)))
  (funcall bind "fn?" (lambda (x) (if (functionp x) :true :false)))
  (funcall bind "keyword?" (lambda (x) (if (keyword-value-p x) :true :false))))
