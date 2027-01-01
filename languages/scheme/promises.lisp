;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct (promise (:constructor promise (kind data))) kind data)

(defun promise-root (p)
  (unless (promise-p p) (error "expected a promise"))
  (loop while (eq (promise-kind p) :link) do (setf p (promise-data p)))
  p)

(defun force-promise (promise)
  (direct-force promise))

(defun expand-delay (node args env kind)
  (unless (= (length args) 1) (fail node "expected one delayed expression"))
  (let ((thunk (at node (list (keyword-at node "lambda") (at node nil) (first args)))))
    (call-at node #'promise (at node kind) (expand-form thunk env))))
