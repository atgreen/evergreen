;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defconstant +doc-constant+ 71 "Constant.")
(defparameter *doc-parameter* 11 "Parameter.")
(defvar *doc-variable* 42 "Variable.")
(mapcar (lambda (s) (documentation s 'variable)) '(+doc-constant+ *doc-parameter* *doc-variable*))
(let ((n 0)) (defvar *doc-variable* (incf n) "Changed.") (list n *doc-variable* (documentation '*doc-variable* 'variable)))
(let ((n 0)) (defparameter *doc-parameter* (incf n) "New.") (list n *doc-parameter* (documentation '*doc-parameter* 'variable)))
(when nil (defvar *doc-skipped* 1 "Skipped."))
(documentation '*doc-skipped* 'variable)
