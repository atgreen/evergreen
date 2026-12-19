;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Binding a COMMON-LISP function name with FLET or LABELS violates its
;;; package lock (CLHS 11.1.2.1.2 item 2); as in SBCL the form signals
;;; an error when it runs. As in SBCL, a standard symbol with no function
;;; definition, such as TYPE (trivia's optimizer binds it), may be bound.
;;; PROGV of standard symbols and TRACE of standard functions are allowed.
(handler-case (let ((*error-output* (make-broadcast-stream))) (eval '(flet ((car (x) x)) (car 1)))) (error () :error))
(handler-case (let ((*error-output* (make-broadcast-stream))) (eval '(labels ((car (x) x)) (car 1)))) (error () :error))
(handler-case (let ((*error-output* (make-broadcast-stream))) (funcall (compile nil '(lambda () (flet ((list (&rest x) x)) (list 1)))))) (error () :error))
(handler-case (let ((*error-output* (make-broadcast-stream))) (eval '(flet (((setf car) (v x) v x)) 1))) (error () :error))
(funcall (compile nil '(lambda (c) (labels ((type (c) (list :type c))) (type c)))) 1)
(eval '(flet ((type (x) (* x 2)) ((setf type) (v x) (list v x))) (list (type 3) (setf (type 4) 5))))
(let ((*error-output* (make-broadcast-stream))) (eval '(flet ((my-car (x) (car x))) (my-car '(1 2)))))
(let ((*error-output* (make-broadcast-stream))) (funcall (compile nil '(lambda (x) (labels ((len (l) (if l (1+ (len (cdr l))) 0))) (len x)))) '(a b c)))
(progv '(*print-base*) '(16) (princ-to-string 255))
(progv (list 'car) (list 1) (symbol-value 'car))
(let ((*trace-output* (make-broadcast-stream))) (list (trace string-upcase) (funcall 'string-upcase "abc") (untrace string-upcase) (string-upcase "x")))
(let ((*trace-output* (make-broadcast-stream))) (trace format) (prog1 (format nil "~A" 1) (untrace format)))
(let ((*trace-output* (make-broadcast-stream))) (trace) )
