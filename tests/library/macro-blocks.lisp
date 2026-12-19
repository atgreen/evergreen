;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; DEFMACRO, DEFINE-COMPILER-MACRO, DEFTYPE, MACROLET, DEFINE-SETF-EXPANDER
;;; and the long form of DEFSETF wrap their bodies in an implicit block
;;; named after the definition, as DEFUN does.
(defmacro mblock (x) (when (integerp x) (return-from mblock `(quote (:early ,x)))) `(quote (:late ,x)))
(list (mblock 1) (mblock a))
(defun cmblock (x) (list :function x))
(progn (define-compiler-macro cmblock (&whole form x) (if (integerp x) (return-from cmblock `(list :compiler ,x)) form)) nil)
(list (funcall (compiler-macro-function 'cmblock) '(cmblock 5) nil) (cmblock 'y))
(deftype tblock (&optional n) (when (eql n 0) (return-from tblock 'null)) 'integer)
(list (typep nil '(tblock 0)) (typep 3 '(tblock)) (typep nil '(tblock)))
(macrolet ((lblock (x) (if (symbolp x) (return-from lblock `(quote ,x)) x))) (list (lblock zz) (lblock (+ 1 2))))
(defvar *cell* (list 0))
(defun cell-ref (c) (car c))
(progn (define-setf-expander cell-ref (c) (let ((v (gensym)) (s (gensym))) (return-from cell-ref (values (list v) (list c) (list s) `(setf (car ,v) ,s) `(car ,v))))) nil)
(progn (setf (cell-ref *cell*) 7) *cell*)
(defun pair-ref (p) (cdr p))
(progn (defsetf pair-ref (p) (new) (return-from pair-ref `(setf (cdr ,p) ,new))) nil)
(let ((p (cons 1 2))) (setf (pair-ref p) 9) p)
;; Not at top level: through EVAL and COMPILE.
(progn (eval '(defmacro eblock (x) (return-from eblock `(quote (:eval ,x))))) (eval '(eblock 1)))
(progn (funcall (compile nil '(lambda () (defmacro cblock (x) (return-from cblock `(quote (:compile ,x))))))) (eval '(cblock 2)))
(progn (eval '(define-compiler-macro eblock2 (x) (return-from eblock2 x))) (funcall (compiler-macro-function 'eblock2) '(eblock2 3) nil))
(progn (eval '(deftype etype () (return-from etype 'integer))) (typep 4 'etype))
