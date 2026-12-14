;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :order-base (:use :cl) (:export :token))
(defvar *before*
  (list (package-name *package*)
        (find-package :late-package)
        (find-package :late-name)
        (package-used-by-list :order-base)
        (find "LATE-PACKAGE" (list-all-packages) :key #'package-name :test #'equal)))
(defpackage :late-package (:use :cl :order-base) (:nicknames :late-name)
  (:export :foo :*during*))
(in-package :late-name)
(defvar *during*
  (list (package-name *package*)
        (eq (find-symbol "FOO" :late-name) 'foo)
        (eq (symbol-package 'foo) *package*)
        (eq (find-symbol "TOKEN" *package*) 'order-base:token)
        (eq (first (package-used-by-list :order-base)) *package*)))
(in-package :cl-user)
(defvar *later* (find-package :dynamic-order))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (make-package :dynamic-order :nicknames '(:dyn-order) :use '(:cl)))
(defun main ()
  (values *before* late-package:*during* *later*
          (eq (symbol-package 'dyn-order::here) (find-package :dynamic-order))
          (eq (find-symbol "HERE" :dynamic-order) 'dyn-order::here)
          (package-name *package*)))
