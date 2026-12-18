;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EVAL of a PROGN, LOCALLY, EVAL-WHEN, MACROLET or SYMBOL-MACROLET
;;; that defines a macro processes its subforms in order, so later ones
;;; use the macro, as at top level.
(eval '(progn (defmacro et-m1 (x) `(list :m1 ,x)) (et-m1 1)))
(eval '(progn (defmacro et-m2 (x) x) (defun et-g2 () (et-m2 2)) (et-g2)))
(eval '(locally (defmacro et-m3 (x) x) (et-m3 3)))
(eval '(eval-when (:execute) (defmacro et-m4 (x) x) (et-m4 4)))
(eval '(macrolet ((et-lm (x) x)) (defmacro et-m5 (x) (list 'et-lm x)) (et-m5 5)))
(eval '(symbol-macrolet ((et-q 6)) (defmacro et-m6 () 'et-q) (et-m6)))
(eval '(progn (define-symbol-macro et-sm7 7) et-sm7))
(eval '(progn (progn (defmacro et-m8 (x) x)) (et-m8 8)))
(multiple-value-list (eval '(progn (defmacro et-m9 (x) x) (values (et-m9 9) 10))))
(eval '(let ((x 11)) (defmacro et-m10 () 12) x))
