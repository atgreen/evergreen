;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; LOAD-TIME-VALUE: COMPILE evaluates the form once, at compile time, in
;;; the global environment; a compiled file evaluates it when loaded.
(defvar *ltv-count* 0)
(defvar *ltv-f* (compile nil '(lambda () (load-time-value (incf *ltv-count*)))))
*ltv-count*
(list (funcall *ltv-f*) (funcall *ltv-f*) *ltv-count*)
(progn (setf *ltv-count* 10) (funcall *ltv-f*))
(defvar *ltv-x* :global)
(funcall (compile nil '(lambda () (let ((*ltv-x* :dynamic)) (load-time-value *ltv-x*)))))
(let ((g (compile nil '(lambda () (load-time-value (list 1)))))) (eq (funcall g) (funcall g)))
(defun ltv-shared () (load-time-value (cons 1 2)))
(eq (ltv-shared) (ltv-shared))
(let ((path (merge-pathnames "egcl-ltv-test.lisp"))) (with-open-file (out path :direction :output :if-exists :supersede) (write-string "(defvar *ltv-file-count* 0) (defun ltv-file () (load-time-value (incf *ltv-file-count*)))" out)) (let ((fasl (let ((*error-output* (make-broadcast-stream))) (compile-file path :verbose nil :print nil)))) (load fasl) (prog1 (list (symbol-value '*ltv-file-count*) (funcall 'ltv-file) (funcall 'ltv-file) (symbol-value '*ltv-file-count*)) (delete-file path) (delete-file fasl))))
