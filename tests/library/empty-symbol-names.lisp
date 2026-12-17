;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; An escaped symbol name may be empty, including after a package marker.
(list (symbol-name :||) (package-name (symbol-package :||)) (eq :|| (intern "" :keyword)))
(list (symbol-name 'cl-user::||) (package-name (symbol-package 'cl-user::||)))
(eq (read-from-string "cl-user::||") (intern "" :cl-user))
(list (symbol-name '#:||) (symbol-package '#:||))
(list (symbol-name :|a|) (symbol-name 'cl-user::|x y|))
(handler-case (read-from-string ":") (error () :error))
(handler-case (read-from-string "cl-user::") (error () :error))
(handler-case (read-from-string "|foo|:") (error () :error))
(let ((sym (intern "" :keyword))) (list (keywordp sym) (keywordp (copy-symbol sym)) (keywordp (make-symbol (symbol-name sym))) (keywordp 'car) (keywordp nil) (keywordp t) (keywordp "") (keywordp (find-package "KEYWORD")) (eq (symbol-package sym) (find-package "KEYWORD"))))
