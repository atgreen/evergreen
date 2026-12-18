;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; serapeum's compiler macro for FNIL (functions.lisp) returns from the
;;; implicit block named after the definition. DEFMACRO, DEFINE-COMPILER-
;;; MACRO and DEFTYPE establish it when loaded from source and when
;;; compiled to a FASL. An unsupplied DEFTYPE &OPTIONAL is * there too,
;;; and DEFSTRUCT's :PRINT-FUNCTION (serapeum's DEFCONSTRUCTOR) works.
;;; tests/ports/run.sh expects MACRO-BLOCKS-PASS.

(defpackage :macro-blocks-test (:use :cl))
(in-package :macro-blocks-test)

(defvar *source* "target/macro-blocks-source.lisp")
(defvar *fasl* "target/macro-blocks-source.fasl")
(with-open-file (out *source* :direction :output :if-exists :supersede)
  (write-string "(defpackage :macro-blocks-probe (:use :cl))
(in-package :macro-blocks-probe)
(defmacro early (x) (when (integerp x) (return-from early `(quote (:early ,x)))) `(quote (:late ,x)))
(defun fnil (x) (list :function x))
(define-compiler-macro fnil (&whole form x)
  (if (constantp x) (return-from fnil `(list :compiler ,x)) form))
(deftype small (&optional n) (when (eql n 0) (return-from small 'null)) 'integer)
(deftype octets (&optional length) `(simple-array (unsigned-byte 8) (,length)))
(defun octet-length (v) (declare (octets v)) (length (the octets v)))
(defstruct (box (:print-function (lambda (o s d) (declare (ignore d)) (format s \"#<BOX ~A>\" (box-v o)))))
  v)
(defun probe ()
  (list (early 1) (early a) (prin1-to-string (make-box :v 1))
        (funcall (compiler-macro-function 'fnil) '(fnil 5) nil)
        (typep nil '(small 0)) (typep 3 '(small))
        (octet-length (make-array 3 :element-type '(unsigned-byte 8)))))
" out))
(defvar *expected* "((:EARLY 1) (:LATE A) \"#<BOX 1>\" (LIST :COMPILER 5) T T 3)")
(defvar *failures* 0)
(defun check (name actual)
  (unless (equal (let ((*package* (find-package "MACRO-BLOCKS-PROBE"))) (prin1-to-string actual))
                 *expected*)
    (incf *failures*)
    (format t "FAIL ~A: ~S~%" name actual)))

(load *source*)
(check "load" (funcall (find-symbol "PROBE" "MACRO-BLOCKS-PROBE")))
(compile-file *source* :output-file (merge-pathnames *fasl*))
(delete-package "MACRO-BLOCKS-PROBE")
(load *fasl*)
(check "fasl" (funcall (find-symbol "PROBE" "MACRO-BLOCKS-PROBE")))
(delete-file *source*)
(delete-file *fasl*)
(format t (if (zerop *failures*) "MACRO-BLOCKS-PASS~%" "MACRO-BLOCKS-FAIL ~D~%") *failures*)
