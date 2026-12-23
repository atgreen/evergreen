;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((n (1+ most-positive-fixnum)) (xs (list* 1 2 3 4))) (list (eq (last xs n) xs) (butlast xs n) (nbutlast xs n) xs))
(list (last (list* 1 2 3 4) 0) (butlast (list 1 2 3) 0) (nbutlast (list 1 2 3) 0))
(defun below-key (x y) (and (realp x) (< x y)))
(sublis '((1 . a) (5 . b) (10 . c)) '(0 3 8 20) :test #'below-key)
(nsublis '((1 . a) (5 . b) (10 . c)) (list 0 3 8 20) :test-not (complement #'below-key))
(mapcan (lambda (v) (if (= 3 v) :last (list v))) '(1 2 3))
(mapcon (lambda (v) (if (cdr v) (list (car v)) :last)) '(1 2 3))
(defun list-error (fn &rest args) (handler-case (apply fn args) (type-error () :rejected)))
(list (list-error #'revappend '(a . b) nil) (list-error #'nbutlast :bad 9) (list-error #'assoc-if #'null '((a . b) :bad)) (list-error #'copy-alist '((a . b) . c)) (list-error #'get-properties '(a 1 . b) '(z)))
