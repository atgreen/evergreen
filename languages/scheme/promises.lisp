;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct (promise (:constructor promise (kind data))) kind data)

(defun promise-root (p)
  (unless (promise-p p) (error "expected a promise"))
  (loop while (eq (promise-kind p) :link) do (setf p (promise-data p)))
  p)

(defun force-promise (promise)
  (if *direct* (direct-force promise) (settled (force-promise-1 promise))))

(defun force-promise-1 (promise)
  (let* ((p (promise-root promise)) (kind (promise-kind p)) (data (promise-data p)))
    (when (eq kind :ready) (return-from force-promise-1 data))
    (push-next
     (lambda (answer)
       ;; Recursive force or re-entry through a saved continuation may
       ;; already have delivered a result. Never replace that answer.
       (when (and (eq (promise-kind p) kind) (eq (promise-data p) data))
         (if (eq kind :delay)
             (setf (promise-kind p) :ready (promise-data p) answer)
             ;; Move the next step to the root and redirect any retained
             ;; aliases back to it. The root keeps no history of the chain.
             (let ((target (promise-root answer)))
               (unless (eq p target)
                 (setf (promise-kind p) (promise-kind target)
                       (promise-data p) (promise-data target)
                       (promise-kind target) :link
                       (promise-data target) p)))))
       (tail-call #'force-promise p)))
    (tail-call data)))

(defun expand-delay (node args env kind)
  (unless (= (length args) 1) (fail node "expected one delayed expression"))
  (let ((thunk (at node (list (keyword-at node "lambda") (at node nil) (first args)))))
    (call-at node #'promise (at node kind) (expand-form thunk env))))
