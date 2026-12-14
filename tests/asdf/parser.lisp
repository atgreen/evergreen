;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun parse-options ()
    (let ((clauses '((:nicknames :p) (:nicknames :q)
                     (:documentation "Parser")
                     (:use-reexport :a :b) (:mix-reexport :c)
                     (:export :x) (:export) (:export :y)
                     (:import-from :a :i) (:import-from :b :j))))
      (let ((form (uiop/package::parse-define-package-form :pkg clauses)))
        (list form (car clauses)
              (uiop/package::parse-define-package-form :empty nil)
              (uiop/package::parse-define-package-form :explicit '((:use) (:recycle))))))))
(defmacro host-options () (list 'quote (parse-options)))
(defun main () (values (host-options) (parse-options)))
