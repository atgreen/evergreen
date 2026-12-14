;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defpackage :pd-source (:use) (:export :source :shared))
(defpackage :pd-origin (:use) (:export :shared :red :blue))
(defpackage :pd (:use :pd-source) (:nicknames :probe)
  (:shadow :private) (:export :z :private :a)
  (:shadowing-import-from :pd-origin :shared)
  (:import-from :pd-origin :red :blue) (:intern :internal))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun describe-package ()
    (uiop/package::package-definition-form :probe :internp t)))
(defmacro host-package-form () (list 'quote (describe-package)))
(defun main ()
  (values (host-package-form) (describe-package)
          (uiop/package::package-definition-form :absent :error nil)))
