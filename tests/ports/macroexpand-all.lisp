;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-EXT:MACROEXPAND-ALL, as the old Evergreen had it, which the
;;; trivial-macroexpand-all port (and through it serapeum) requires.
;;; tests/ports/run.sh expects MACROEXPAND-ALL-PASS.

(defpackage :macroexpand-all-test (:use :cl) (:import-from :egcl-ext #:macroexpand-all))
(in-package :macroexpand-all-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form (error (e) (list :error (type-of e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defmacro expanded-number () 41)
(defmacro initial-value () 7)
(define-symbol-macro global-expansion 42)
(defmacro expand-here (form &environment env) (list 'quote (macroexpand-all form env)))
(defun cm-target () 9)
(define-compiler-macro cm-target () 99)
(defmacro boom () (error "expected"))

(check "exported" (nth-value 1 (find-symbol "MACROEXPAND-ALL" "EGCL-EXT")) :external)
(check "quoted data" (macroexpand-all '(list '(expanded-number) (expanded-number)))
       '(list '(expanded-number) 41))
(check "local macros disappear"
       (macroexpand-all '(macrolet ((m (x) (list '+ x 1))) (symbol-macrolet ((x 8)) (m x))))
       '(+ 8 1))
(check "loop runs" (eval (macroexpand-all '(loop repeat 3 count t))) 3)
(let ((expanded (macroexpand-all
                 '(symbol-macrolet ((x 11) (xp 99) (z 33))
                   (lambda (&optional (x (initial-value) xp) &key ((:other y) x yp) &aux (z y))
                     (list x xp y yp z))))))
  (check "lambda list scope" expanded
         '(lambda (&optional (x 7 xp) &key ((:other y) x yp) &aux (z y)) (list x xp y yp z)))
  (check "lambda list runs" (funcall (eval expanded)) '(7 nil 7 nil 7)))
(check "optional initform outside its variable"
       (macroexpand-all '(symbol-macrolet ((x 11)) (lambda (&optional (x x)) x)))
       '(lambda (&optional (x 11)) x))
(check "global symbol macro" (macroexpand-all 'global-expansion) 42)
(check "environment handle"
       (macrolet ((m () 12)) (symbol-macrolet ((x 23)) (expand-here (list (m) x))))
       '(list 12 23))
(check "null environment"
       (symbol-macrolet ((local-only 77)) (macroexpand-all 'local-only nil))
       'local-only)
(check "bad environment" (handler-case (macroexpand-all 'x 123) (program-error () :program-error))
       :program-error)
(check "no compiler macros" (macroexpand-all '(cm-target)) '(cm-target))
(check "flet shadows" (eval (macroexpand-all '(flet ((cm-target () 1)) (cm-target)))) 1)
(check "labels shadows" (eval (macroexpand-all '(labels ((cm-target () 2)) (cm-target)))) 2)
(check "let shadows a symbol macro"
       (macroexpand-all '(symbol-macrolet ((x 1)) (list x (let ((x 2)) x))))
       '(list 1 (let ((x 2)) x)))
(check "setq of a symbol macro"
       (macroexpand-all '(symbol-macrolet ((x (car y))) (setq x 3)))
       '(setf (car y) 3))
(check "defun body" (macroexpand-all '(defun f (a) (when a (expanded-number))))
       '(defun f (a) (if a (progn 41) nil)))
(check "multiple-value-bind"
       (macroexpand-all '(symbol-macrolet ((a 5)) (multiple-value-bind (a) (values a) a)))
       '(multiple-value-bind (a) (values 5) a))
(check "nested binding in macro expansion"
       (eval (macroexpand-all
              '(symbol-macrolet ((x 5))
                (macrolet ((m () '(multiple-value-bind (x) (values (1+ x)) x))) (m)))))
       6)
(check "dotimes count outside binding, body and result inside"
       (eval (macroexpand-all
              '(symbol-macrolet ((i 3))
                (let ((sum 0)) (dotimes (i i (list i sum)) (incf sum i))))))
       '(3 3))
(check "dotimes tags and declarations"
       (macroexpand-all '(symbol-macrolet ((skip 5))
                           (dotimes (i 2) (declare (ignore i)) (go skip) skip)))
       '(dotimes (i 2) (declare (ignore i)) (go skip) skip))
(check "expansion runs"
       (eval (macroexpand-all '(let ((s 0)) (dolist (i '(1 2 3 4)) (incf s i)) s)))
       10)
(check "handler-case runs" (eval (macroexpand-all '(handler-case (error "x") (error () 2)))) 2)
(check "expansion errors propagate"
       (handler-case (macroexpand-all '(list (boom))) (error () :error)) :error)
(check "macro definitions refused"
       (handler-case (macroexpand-all '(defmacro unsupported (x) x)) (program-error () :program-error))
       :program-error)
(format t (if (zerop *failures*) "MACROEXPAND-ALL-PASS~%" "MACROEXPAND-ALL-FAIL ~D~%") *failures*)
