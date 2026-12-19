;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Defining macros evaluated by EVAL, or written below top level, take
;;; effect as top-level forms do (CLHS 3.2.3.1) and return what the
;;; standard says the macro returns.

(defun ed-value (form)
  (handler-case (let ((v (multiple-value-list (eval form))))
                  (mapcar (lambda (x)
                            (cond ((packagep x) (list :package (package-name x)))
                                  ((typep x 'method) :method)
                                  ((functionp x) :function)
                                  ((typep x 'class) (list :class (class-name x)))
                                  (t x)))
                          v))
    (error (e) (list :error (type-of e)))))

(list (ed-value '(defvar *ed-v* 1)) (symbol-value '*ed-v*))
(list (ed-value '(defvar *ed-v* 2)) (symbol-value '*ed-v*))
(list (ed-value '(deftype ed-type () 'integer)) (typep 3 'ed-type))
(list (ed-value '(defclass ed-class () ((a :initarg :a :reader ed-a))))
      (ed-a (make-instance 'ed-class :a 5)))
(list (ed-value '(defgeneric ed-gf (x))) (ed-value '(defmethod ed-gf ((x integer)) (* 2 x))) (ed-gf 21))
(list (ed-value '(defstruct ed-struct a)) (ed-struct-a (make-ed-struct :a 7)))
(list (ed-value '(define-condition ed-condition (error) ())) (typep (make-condition 'ed-condition) 'error))
(ed-value '(defpackage :ed-package (:use :cl)))
(let ((*package* *package*)) (list (ed-value '(in-package :ed-package)) (package-name *package*)))
(ed-value '(define-modify-macro ed-double (factor) *))
(let ((x 4)) (ed-double x 2) x)
(ed-value '(progn (defvar *ed-w* 3) *ed-w*))

;; The same forms below top level, in a LET.
(list (let ((y 5)) (defvar *ed-lexical* y)) (symbol-value '*ed-lexical*))
(progn (let () (defclass ed-class-2 () ((a :initform 3 :reader ed-a2)))) (ed-a2 (make-instance 'ed-class-2)))
(progn (let () (defstruct ed-struct-2 a)) (ed-struct-2-a (make-ed-struct-2 :a 9)))
(let ((*package* *package*)) (let () (in-package :ed-package)) (package-name *package*))
