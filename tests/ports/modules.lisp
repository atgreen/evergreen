;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Built-in modules: REQUIRE accepts them quietly, they are in *MODULES*,
;;; and ASDF systems can name them in :DEPENDS-ON. tests/ports/run.sh
;;; expects MODULES-PASS.

(defpackage :modules-test (:use :cl))
(in-package :modules-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e) (princ-to-string e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defparameter *names*
  '("EGCL-EXT" "EGCL-THREAD" "EGCL-FIBER" "EGCL-MOP" "EGCL-GRAY-STREAMS" "EGCL-FFI"
    "EGCL-POSIX" "EGCL-SOCKETS" "EGCL-MACROEXPAND-ALL" "EGCL-CONCURRENCY"))

(defun quiet-require (module)
  ;; Everything REQUIRE prints, on either stream, and its first value.
  (let* ((value nil)
         (text (with-output-to-string (out)
                 (let ((*standard-output* out) (*error-output* out) (*trace-output* out))
                   (setf value (require module))))))
    (list value text)))

(dolist (name *names*)
  (check (list :modules name) (and (member name *modules* :test #'string=) t) t)
  (check (list :keyword name) (quiet-require (intern name :keyword)) '(nil ""))
  (check (list :string name) (quiet-require (string-downcase name)) '(nil ""))
  (check (list :system name) (and (asdf:find-system (string-downcase name) nil) t) t))

;; An ASDF system may depend on a built-in module by name.
(asdf:defsystem "modules-test-client" :depends-on ("egcl-sockets" "egcl-concurrency" "egcl-thread"))
(check :depends-on (progn (asdf:load-system "modules-test-client") t) t)

;; A module nobody provides is still an error, and loading nothing does
;; not print a bare deprecation warning.
(check :missing
       (let ((text (with-output-to-string (out)
                     (let ((*error-output* out))
                       (handler-case (require :egcl-no-such-module) (error () nil))))))
         (search "DEPRECATED" text))
       nil)
(check :missing-signals (handler-case (progn (require :egcl-no-such-module) :loaded) (error () :error)) :error)

(format t "~:[MODULES-FAIL~;MODULES-PASS~]~%" (zerop *failures*))
