;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct (parameter (:constructor parameter (initial converter))) initial converter)
(defvar *parameter-procedures* (make-hash-table :test 'eq :weakness :key))
(defvar *parameters* nil)

(defun register-parameter (value converter)
  (let* ((key (parameter value converter))
         (proc (lambda (&optional (new nil supplied))
                (block parameter-procedure
                 (when (and *direct* supplied)
                   (let ((entry (assoc key *parameters*))
                         (value (funcall converter new)))
                     (if entry (setf (cdr entry) value) (setf (parameter-initial key) value))
                     (return-from parameter-procedure +unspecified+)))
                 (settled
                 (let ((entry (assoc key *parameters*)))
                   (cond (supplied
                          ;; SRFI 39 updates the innermost dynamic cell after
                          ;; the converter has successfully returned.
                          (push-next (lambda (value)
                                       (if entry (setf (cdr entry) value)
                                           (setf (parameter-initial key) value))
                                       +unspecified+))
                          (tail-call converter new))
                         (entry (cdr entry))
                         (t (parameter-initial key)))))))))
    (setf (gethash proc *parameter-procedures*) key)
    proc))

(defun make-parameter (initial &optional (converter #'identity))
  (when *direct*
    (return-from make-parameter (register-parameter (funcall converter initial) converter)))
  (settled
    (push-next (lambda (value) (register-parameter value converter)))
    (tail-call converter initial)))

(defun convert-parameters (body args outer bindings)
  (settled (convert-parameters-1 body args outer bindings)))

(defun convert-parameters-1 (body args outer bindings)
  ;; Run converters in the original environment. A converter may itself
  ;; save the pending work, so keep each partial set of bindings immutable.
  (if args
      (let ((key (gethash (first args) *parameter-procedures*)))
        (unless key (error "expected a parameter"))
        (push-next (lambda (value)
                     (tail-call #'convert-parameters body (cddr args) outer
                                (acons key value bindings))))
        (tail-call (parameter-converter key) (second args)))
      (dynamic-wind (lambda () (setf *parameters* bindings))
                    body
                    (lambda () (setf *parameters* outer)))))

(defun parameterize (body &rest args)
  (if *direct*
      (direct-parameterize body args)
      (convert-parameters body args *parameters* *parameters*)))

(defun expand-parameterize (node args env)
  (unless (cdr args) (fail node "missing parameterize body"))
  (let ((body (at node (list* (keyword-at node "lambda") (at node nil) (cdr args))))
        (bindings (loop for binding in (proper-items (first args))
                        for pair = (proper-items binding)
                        do (unless (= (length pair) 2) (fail binding "invalid parameter binding"))
                        append (expand-forms pair env))))
    (apply #'call-at node #'parameterize (expand-form body env) bindings)))
