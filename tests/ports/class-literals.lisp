;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; serapeum's threads.lisp specializes a method on
;;; #.(CLASS-OF (BT:MAKE-RECURSIVE-LOCK)), and COMPILE-FILEs it. A class
;;; object as a specializer, or as a literal, compiles to a FASL: a named
;;; class loads as (FIND-CLASS 'NAME). tests/ports/run.sh expects
;;; CLASS-LITERALS-PASS.

(defpackage :class-literals-test (:use :cl))
(in-package :class-literals-test)

(defvar *source* "target/class-literals-source.lisp")
(defvar *fasl* "target/class-literals-source.fasl")
(with-open-file (out *source* :direction :output :if-exists :supersede)
  (write-string "(defpackage :class-literals-probe (:use :cl))
(in-package :class-literals-probe)
(defgeneric monitor (x))
(defmethod monitor ((object #.(class-of (egcl-thread:make-mutex :recursive t)))) :mutex)
(progn (defmethod monitor ((object #.(find-class 'integer))) :integer))
(defmethod monitor ((object t)) :other)
(defun class-literal () #.(find-class 'egcl-thread:condition-variable))
(defun probe ()
  (list (monitor (egcl-thread:make-mutex)) (monitor 3) (monitor \"s\")
        (eq (class-literal) (class-of (egcl-thread:make-condition-variable)))))
" out))
(defvar *expected* '(:mutex :integer :other t))
(defvar *failures* 0)
(defun check (name actual)
  (unless (equal actual *expected*)
    (incf *failures*)
    (format t "FAIL ~A: ~S~%" name actual)))

(load *source*)
(check "load" (funcall (find-symbol "PROBE" "CLASS-LITERALS-PROBE")))
(compile-file *source* :output-file (merge-pathnames *fasl*))
(delete-package "CLASS-LITERALS-PROBE")
(load *fasl*)
(check "fasl" (funcall (find-symbol "PROBE" "CLASS-LITERALS-PROBE")))
(delete-file *source*)
(delete-file *fasl*)
(format t (if (zerop *failures*) "CLASS-LITERALS-PASS~%" "CLASS-LITERALS-FAIL ~D~%") *failures*)
