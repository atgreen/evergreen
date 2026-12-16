;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; CL:COMPILE: lambda expressions, existing and new definitions, macros.
(funcall (compile nil '(lambda (x) (* x 2))) 21)
(multiple-value-bind (f w e) (compile nil '(lambda () 1)) (list (functionp f) w e))
(defun compile-test-a (x) (1+ x))
(list (compile 'compile-test-a) (compile-test-a 1))
(compile 'compile-test-b '(lambda (x) (+ x 10)))
(compile-test-b 1)
(defmacro compile-test-m () 1)
(compile 'compile-test-m (lambda (form env) (declare (ignore form env)) 99))
(compile-test-m)
(funcall (compile nil #'car) '(5 6))
(compile '(setf compile-test-c) '(lambda (v x) (cons v x)))
(funcall #'(setf compile-test-c) 1 2)
(funcall (compile nil '(lambda (&optional (a 3) &key (b 4)) (list a b))) 1 :b 2)
