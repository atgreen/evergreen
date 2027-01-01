;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct (parameter (:constructor parameter (initial converter))) initial converter)
(defvar *parameter-procedures* (make-hash-table :test 'eq :weakness :key))
(defvar *parameters* nil)

(defun register-parameter (value converter)
  (let* ((key (parameter value converter))
         (proc (lambda (&optional (new nil supplied))
                 (let ((entry (assoc key *parameters*)))
                   (cond (supplied
                          ;; SRFI 39 updates the innermost dynamic cell after
                          ;; the converter has successfully returned.
                          (let ((value (scall converter new)))
                            (if entry (setf (cdr entry) value)
                                (setf (parameter-initial key) value))
                            +unspecified+))
                         (entry (cdr entry))
                         (t (parameter-initial key)))))))
    (setf (gethash proc *parameter-procedures*) key)
    proc))

(defun make-parameter (initial &optional (converter #'identity))
  (register-parameter (scall converter initial) converter))

(defun parameterize (body &rest args)
  (direct-parameterize body args))

(defun expand-parameterize (node args env)
  (unless (cdr args) (fail node "missing parameterize body"))
  (let ((body (at node (list* (keyword-at node "lambda") (at node nil) (cdr args))))
        (bindings (loop for binding in (proper-items (first args))
                        for pair = (proper-items binding)
                        do (unless (= (length pair) 2) (fail binding "invalid parameter binding"))
                        append (expand-forms pair env))))
    (apply #'call-at node #'parameterize (expand-form body env) bindings)))
