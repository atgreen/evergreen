;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; An OPTIMIZE proclamation in a loaded file, source or compiled, ends
;;; with the file. Its other proclamations remain in effect.
(defun lp-policy () (let ((policy #+sbcl (progn (require :sb-cltl2) (funcall (intern "DECLARATION-INFORMATION" "SB-CLTL2") 'optimize)) #-sbcl (egcl-cltl2:declaration-information 'optimize))) (list (second (assoc 'debug policy)) (second (assoc 'safety policy)))))
(lp-policy)
(let ((path (merge-pathnames "egcl-load-policy-test.lisp"))) (with-open-file (out path :direction :output :if-exists :supersede) (write-string "(declaim (optimize (debug 3) (safety 0)) (special *lp-special*)) (defvar *lp-inside* (lp-policy))" out)) (prog1 (progn (load path) (list (symbol-value '*lp-inside*) (lp-policy))) (delete-file path)))
(let ((path (merge-pathnames "egcl-load-policy-test2.lisp"))) (with-open-file (out path :direction :output :if-exists :supersede) (write-string "(declaim (optimize (debug 3))) (defvar *lp-inside-2* (lp-policy))" out)) (let ((fasl (compile-file path :verbose nil :print nil))) (prog1 (list (lp-policy) (progn (load fasl) (list (symbol-value '*lp-inside-2*) (lp-policy)))) (delete-file path) (delete-file fasl))))
(let ((y 1)) (declare (ignorable y)) (funcall (compile nil '(lambda () (let ((*lp-special* 5)) (symbol-value '*lp-special*))))))
(progn (proclaim '(optimize (debug 2))) (prog1 (lp-policy) (proclaim '(optimize (debug 1)))))
