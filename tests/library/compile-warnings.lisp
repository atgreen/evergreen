;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Compare diagnostics reaching both compilers and warnings handled
;;; within the source. tests/asdf/repl.py checks flags for warnings
;;; muffled by the caller, where EGCL differs from SBCL.
(let ((*error-output* (make-broadcast-stream))) (multiple-value-bind (f w e) (compile nil '(lambda () (+ 1 2))) (list (functionp f) w e)))
(let ((*error-output* (make-broadcast-stream))) (multiple-value-bind (f w e) (compile nil '(lambda () (macrolet ((m () (warn "x") 1)) (m)))) (list (functionp f) w e)))
(let ((*error-output* (make-broadcast-stream))) (multiple-value-bind (f w e) (compile nil '(lambda () (macrolet ((m () (warn 'style-warning) 1)) (m)))) (list (functionp f) w e)))
(multiple-value-bind (f w e) (compile nil '(lambda () (macrolet ((m () (handler-bind ((warning #'muffle-warning)) (warn "local")) 1)) (m)))) (list (funcall f) w e))
(let ((*error-output* (make-broadcast-stream))) (multiple-value-bind (f w e) (compile nil '(lambda () (setq %cw-undefined 1))) (list (functionp f) w e)))
(let ((*error-output* (make-broadcast-stream))) (multiple-value-bind (f w e) (compile nil '(lambda () %cw-undefined-2)) (list (functionp f) w e)))
(handler-case (compile nil '(lambda () %cw-undefined-3)) (warning (w) (list (typep w 'simple-warning) (typep w 'style-warning))))
(let ((seen nil)) (handler-bind ((warning (lambda (c) (setf seen t) (muffle-warning c)))) (list (functionp (compile nil '(lambda () %cw-undefined-4))) seen)))
(defvar *cw-defined* 1)
(multiple-value-bind (f w e) (compile nil '(lambda () (list *cw-defined* *print-base* *load-pathname* *readtable* *random-state* *gensym-counter* *break-on-signals* *debugger-hook* *read-default-float-format* *trace-output* *query-io* *compile-file-pathname* most-positive-fixnum pi))) (list (functionp f) w e))
(multiple-value-bind (f w e) (compile nil '(lambda (x) (let ((y x)) (declare (special y)) (symbol-macrolet ((z y)) z)))) (list (functionp f) w e))
(let ((path (merge-pathnames "egcl-compile-warnings-test.lisp"))) (with-open-file (out path :direction :output :if-exists :supersede) (write-string "(defun cw-file () 1) (eval-when (:compile-toplevel) (handler-bind ((warning #'muffle-warning)) (warn \"local\")))" out)) (multiple-value-bind (fasl w e) (compile-file path :verbose nil :print nil) (prog1 (list (not (null fasl)) w e) (delete-file path) (when fasl (delete-file fasl)))))
(let ((path (merge-pathnames "egcl-compile-warnings-test2.lisp"))) (with-open-file (out path :direction :output :if-exists :supersede) (write-string "(defun cw-file2 () %cw-undefined-5)" out)) (multiple-value-bind (fasl w e) (let ((*error-output* (make-broadcast-stream))) (compile-file path :verbose nil :print nil)) (prog1 (list (not (null fasl)) w e) (delete-file path) (when fasl (delete-file fasl)))))
(let ((path #p"egcl-style-warning-probe.lisp") (*error-output* (make-broadcast-stream)))
  (with-open-file (out path :direction :output :if-exists :error)
    (write-string "(eval-when (:compile-toplevel) (warn 'style-warning))" out))
  (unwind-protect
       (flet ((flags () (cdr (multiple-value-list (compile-file path :verbose nil :print nil)))))
         (flags))
    (delete-file path)
    (let ((out (compile-file-pathname path))) (when (probe-file out) (delete-file out)))))
