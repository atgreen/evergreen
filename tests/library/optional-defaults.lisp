;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun opt-args (a &optional b (c (list a b) present) d (e (list c d present))) (list a b c present d e))
(opt-args 1)
(opt-args 1 nil nil)
(opt-args 1 0 2 3 nil)
(defun opt-wide (a b c d e f &optional g h (i (list g h)) &rest more) (list a b c d e f g h i more))
(opt-wide 1 2 3 4 5 6)
(opt-wide 1 2 3 4 5 6 7)
(apply #'opt-wide '(1 2 3 4 5 6 7 8 9 10 11))
(defvar *opt-value* 42)
(defun opt-scope (&optional *opt-value* (x (list *opt-value*))) (list *opt-value* x))
(list (opt-scope) (opt-scope 7) *opt-value*)
(defun opt-closure (x) (lambda (&optional y (z (list x y))) (list x y z)))
(funcall (opt-closure 8))
(funcall (opt-closure 8) 9)
(defun opt-simple (&optional a b c) (list a b c))
(loop for args in '(nil (1) (2 3) (nil nil 0)) collect (apply #'opt-simple args))
