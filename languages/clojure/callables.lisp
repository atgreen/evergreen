;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun keyword-value-p (x)
  (and (symbolp x) (eq (symbol-package x) (find-package :evergreen.clojure.keywords))))

(defun callable-p (x)
  (or (functionp x) (consp x) (keyword-value-p x) (name-p x) (pvec-p x)
      (and (pmap-p x) (not (pmap-record x)))))

(defun call-target (x)
  ;; Native functions stay on the ordinary Core call path. Resolve Vars
  ;; at invocation time so that a saved Var sees later redefinitions.
  (cond ((functionp x) x)
        ((consp x) (lambda (&rest args) (apply (call-target (var-value x)) args)))
        ((or (keyword-value-p x) (name-p x))
         (lambda (collection &optional default) (lookup collection x default)))
        ((pvec-p x) (lambda (index) (vec-nth x index)))
        ((and (pmap-p x) (not (pmap-record x)))
         (if (pmap-set-p x) (lambda (key) (lookup x key))
             (lambda (key &optional default) (lookup x key default))))
        (t (error "value is not callable"))))

(defun emit-call (homes)
  ;; The operator and arguments have already been evaluated once.
  (apply #'result :invoke (result :invoke (literal #'call-target) (car homes)) (cdr homes)))

(defun callable-procedures (bind)
  (funcall bind "ifn?" (lambda (x) (if (callable-p x) :true :false)))
  (funcall bind "fn?" (lambda (x) (if (functionp x) :true :false)))
  (funcall bind "keyword?" (lambda (x) (if (keyword-value-p x) :true :false))))
