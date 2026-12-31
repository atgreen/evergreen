;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Indirect calls compiled by T2 the way a language frontend's saved
;;; runtime is: from the Core EGCL kept at load time. An indirect call
;;; whose results all go to a packet (SAVE-INVOKE not followed by
;;; RETURN-SAVED) once lost its register arguments to the PREPARE
;;; helper (eg2-3u5a). Run by t2-indirect-calls.py on x86-64.

(defpackage :t2-indirect-calls (:use :cl))
(in-package :t2-indirect-calls)

(defun t2 (function)
  (multiple-value-bind (core pools) (egcl.xc::loaded-core function)
    (egcl-prim:install-code
     (coerce (egcl.xc::emit-assigned-x64 (egcl.xc::build-assigned-machine core 1 1 :target :x64))
             'simple-vector)
     (vector (aref pools 0) (aref pools 1) (aref pools 2) (aref pools 3)))))

(defun collect (&rest arguments) arguments)
(defun none () (values 1 2))
(defun one (x) (values x (list x)))
(defun two (x y) (values x y))
(defun three (x y z) (values x y z))

;; Every result of the inner call is passed on: a packet.
(defun spread-0 (g h) (multiple-value-call g (funcall h)))
(defun spread-1 (g h x) (multiple-value-call g (funcall h x)))
(defun spread-2 (g h x y) (multiple-value-call g (funcall h x y)))
(defun spread-3 (g h x y z) (multiple-value-call g (funcall h x y z)))
(defun spread-kept (g h x y) (list y (multiple-value-call g (funcall h x)) x))
;; Results bound to registers, a tail call, and the callee as its own argument.
(defun bound (g x) (multiple-value-bind (a b) (funcall g x) (list a b)))
(defun as-list (g x) (multiple-value-list (funcall g x)))
(defun tail (g x y) (funcall g y x))
(defun self (g x) (funcall g g x))

(defun check (name &rest arguments)
  (let ((want (apply name arguments))
        (got (apply (t2 (fdefinition name)) arguments)))
    (format t "~A ~(~A~)~%" (if (equal want got) "ok" "FAIL") name)
    (unless (equal want got) (format t "  wanted ~S~%  got    ~S~%" want got))))

(check 'spread-0 #'collect #'none)
(check 'spread-1 #'collect #'one 4)
(check 'spread-2 #'collect #'two 4 5)
(check 'spread-3 #'collect #'three 4 5 6)
(check 'spread-kept #'collect #'one 4 5)
(check 'bound #'one 4)
(check 'as-list #'one 4)
(check 'tail #'collect 1 2)
(check 'self (lambda (g x) (list (functionp g) x)) 7)
