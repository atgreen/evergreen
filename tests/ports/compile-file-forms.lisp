;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Top-level forms the ocicl build compiles to FASLs: a DEFTYPE a later
;;; macro asks SUBTYPEP about (serapeum's DISPATCH-CASE), a package UIOP
;;; makes directly (serapeum's exporting.lisp), a declaration this
;;; compiler cannot represent, a constant named by an uninterned symbol
;;; (zip), a string literal with a fill pointer, a nonconstant EQL
;;; specializer (ocicl.lisp), and an EQUALP constant redefined (bordeaux-
;;; threads, ironclad). tests/ports/run.sh expects COMPILE-FILE-FORMS-PASS.

(defpackage :compile-file-forms-test (:use :cl))
(in-package :compile-file-forms-test)

(defvar *source* "target/compile-file-forms-source.lisp")
(defvar *fasl* "target/compile-file-forms-source.fasl")
(with-open-file (out *source* :direction :output :if-exists :supersede)
  (write-string "(defpackage :cff-probe (:use :cl))
(in-package :cff-probe)
(deftype key-designator () '(or null symbol function))
(defmacro subtype-now (type) (multiple-value-bind (a b) (subtypep 'null type) `'(,a ,b)))
(uiop:define-package :cff-probe.exporting (:use) (:export :thing))
(defmacro cff-probe.exporting:thing (x) x)
(defun declared (x) (declare (type (or structure-object standard-object) x)) (type-of x))
(defmacro def-len (fields &key (length (gensym)))
  `(progn (defconstant ,length ,(* 2 fields)) (defun record-length () ,length)))
(def-len 3)
(defmacro banner () (with-output-to-string (o) (format o \"v~D\" 2)))
(defvar *thing* (list :the-thing))
(defgeneric describe-it (x))
(defmethod describe-it ((x (eql (first *thing*)))) :matched)
(defmethod describe-it (x) (list :other x))
(defconstant +table+ (if (boundp '+table+) (symbol-value '+table+) (vector 1 2 3)))
(defun probe ()
  (list (subtype-now key-designator) (cff-probe.exporting:thing 4)
        (declared (make-condition 'simple-error)) (record-length) (banner)
        (describe-it :the-thing) (describe-it 3) +table+))
" out))
(defvar *expected* "((T T) 4 SIMPLE-ERROR 6 \"v2\" :MATCHED (:OTHER 3) #(1 2 3))")
(defvar *failures* 0)
(defun check (name actual)
  (unless (equal (let ((*package* (find-package "CFF-PROBE"))) (prin1-to-string actual)) *expected*)
    (incf *failures*)
    (format t "FAIL ~A: ~S~%" name actual)))

(compile-file *source* :output-file (merge-pathnames *fasl*))
(load *fasl*)
(check "fasl" (funcall (find-symbol "PROBE" "CFF-PROBE")))
(delete-file *source*)
(delete-file *fasl*)
(format t (if (zerop *failures*) "COMPILE-FILE-FORMS-PASS~%" "COMPILE-FILE-FORMS-FAIL ~D~%") *failures*)
