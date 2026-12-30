;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; DEFGENERIC :GENERIC-FUNCTION-CLASS and ENSURE-GENERIC-FUNCTION
;;; (GitHub #780): the generic is an instance of the named subclass of
;;; STANDARD-GENERIC-FUNCTION, at the REPL and from a compiled file.
;;; Compared with SBCL.
#+sbcl (progn (defpackage :egcl-mop (:use) (:import-from :sb-mop #:funcallable-standard-class) (:export #:funcallable-standard-class)) t)
#-sbcl t
(progn (defclass gc-gf (standard-generic-function) () (:metaclass egcl-mop:funcallable-standard-class)) t)
(progn (defgeneric gc-g (x) (:generic-function-class gc-gf) (:method ((x symbol)) 1)) t)
(list (class-name (class-of #'gc-g)) (typep #'gc-g 'gc-gf) (typep #'gc-g 'generic-function)
      (typep #'gc-g 'function) (gc-g 'a) (functionp #'gc-g))
(progn (defmethod gc-kind ((g gc-gf)) :gc-gf) (defmethod gc-kind ((g standard-generic-function)) :std)
       (defgeneric gc-plain (x)) t)
(list (gc-kind #'gc-g) (gc-kind #'gc-plain))
(list (class-name (class-of (ensure-generic-function 'gc-h :generic-function-class 'gc-gf :lambda-list '(x))))
      (progn (defmethod gc-h ((x integer)) (* x 2)) (gc-h 21))
      (eq (ensure-generic-function 'gc-plain) #'gc-plain)
      (handler-case (ensure-generic-function 'car) (error () :error)))
(let ((path (merge-pathnames "egcl-mop-gf-class-test.lisp")))
  (with-open-file (out path :direction :output :if-exists :supersede)
    (write-string "(defgeneric gc-file (x) (:generic-function-class gc-gf) (:method (x) (list :file x)))" out))
  (load (compile-file path :verbose nil :print nil))
  (prog1 (list (class-name (class-of #'gc-file)) (gc-file 3))
    (delete-file path)
    (delete-file (compile-file-pathname path))))
