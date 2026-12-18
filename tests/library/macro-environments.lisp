;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SUBTYPEP, TYPEP and FIND-CLASS accept the environment a macro
;;; receives with &ENVIRONMENT, in the macro body and in a function it
;;; calls (serapeum's WITH-SUBTYPE-DISPATCH calls SUBTYPEP so).
(defmacro envm (&environment env) `'(,(subtypep 'fixnum 'integer env) ,(typep 1 'fixnum env)))
(list (envm) (let ((x 1)) (declare (ignorable x)) (envm)) (funcall (compile nil '(lambda () (envm)))))
(defun env-facts (a b env) (list (multiple-value-list (subtypep a b env)) (typep 1 a env) (class-name (find-class 'integer t env))))
(defmacro envf (a b &environment env) `',(env-facts a b env))
(list (envf fixnum integer) (envf string integer) (let ((y 2)) (declare (ignorable y)) (envf bit fixnum)))
(funcall (compile nil '(lambda () (envf (integer 0 3) (mod 4)))))
