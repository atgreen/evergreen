;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let* ((s (gensym)) (p (list :key (list 1))) (fn (lambda () (values 1 2 3))))
  (setf (symbol-value s) 42 (symbol-function s) fn (symbol-plist s) p)
  (let ((copy (copy-symbol s t)) (plain (copy-symbol s)))
    (list (symbol-value copy) (eq fn (symbol-function copy)) (eq (get s :key) (get copy :key))
          (eq p (symbol-plist copy)) (symbol-package copy) (multiple-value-list (eval (list copy)))
          (boundp plain) (fboundp plain) (symbol-plist plain))))
(let ((s (gensym))) (eval (list 'defparameter s t)) (list (boundp s) (symbol-value s) (eval s)))
(let ((s (gensym))) (eval (list 'defconstant s t)) (list (boundp s) (symbol-value s) (eval s)))
(let ((s (gensym))) (eval (list 'defvar s t)) (list (boundp s) (symbol-value s) (eval s)))
(let ((s (gensym))) (eval (list 'defvar s)) (boundp s))
(let ((prefix (list 1))) (handler-case (gensym prefix) (type-error (e) (eq prefix (type-error-datum e)))))
(let ((prefix (list 1))) (handler-case (gentemp prefix) (type-error (e) (eq prefix (type-error-datum e)))))
