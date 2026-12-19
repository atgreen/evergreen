;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A compiler macro function accepts NIL for the null lexical
;;; environment (serapeum's OP walker calls * this way). The expansions
;;; differ between implementations, so compare what they evaluate to.
(defun cm-value (name form)
  (let ((cmf (compiler-macro-function name)))
    (if cmf (eval (funcall cmf form nil)) (eval form))))
(list (cm-value '* '(* 6 7)) (cm-value 'mapcar '(mapcar #'1+ '(1 2))) (cm-value 'format '(format nil "~A!" 5)) (cm-value 'first '(first '(a b))) (cm-value 'position '(position 3 '(1 2 3))) (cm-value 'typep '(typep 1 'fixnum)))
(let ((*macroexpand-hook* 'funcall)) (eval (funcall *macroexpand-hook* (or (compiler-macro-function '*) (lambda (f e) (declare (ignore e)) f)) '(* 2 0) nil)))
(defun cm-mine (x) (list :function x))
(progn (define-compiler-macro cm-mine (&whole w x &environment env) (if (constantp x env) `(list :compiler ,x) w)) nil)
(list (funcall (compiler-macro-function 'cm-mine) '(cm-mine 3) nil) (funcall (compiler-macro-function 'cm-mine) '(cm-mine y) nil))
(eq (compiler-macro-function 'cm-mine) (compiler-macro-function 'cm-mine))
