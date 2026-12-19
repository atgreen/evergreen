;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(handler-case (values 1 2 3) (error () :bad))
(handler-case (values) (error () :bad))
(handler-case (values 1 2) (:no-error (x y) (values y x)))
(handler-case (values 1 2) (error () :bad) (:no-error (x y) (values y x)))
(handler-case (error 'type-error :datum 42 :expected-type 'string) (warning () :bad) (type-error (c) (values (type-error-datum c) :chosen)) (error () :bad))
(handler-case (error "boom") (condition () :first) (error () :second))
(handler-case (error "boom") (error () (values)))
(handler-case (handler-case (error "first") (error () (error "second"))) (error (c) (simple-condition-format-control c)))
(handler-case (handler-case 3 (:no-error (x) (error "second")) (error () :bad)) (error () :outside))
(let ((x :start)) (handler-case (unwind-protect (error "exit") (setf x :clean)) (error () x)))
(handler-case (handler-bind ((error (lambda (c) (declare (ignore c)) nil))) (error "error")) (error () :recovered))
(handler-case (signal 'simple-warning) ((or error warning) (c) (type-of c)))
(let ((a 0)) (handler-bind ((error (lambda (c) (declare (ignore c)) (incf a)))) (handler-case (error "hidden") (error () a))))
(multiple-value-bind (v c) (ignore-errors (error "test")) (values v (typep c 'error)))
(handler-case (values :no-clauses))
