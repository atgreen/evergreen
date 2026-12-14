;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Append to the provider so the compile-time UIOP definitions are in scope.
(in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun reification-results ()
    (let* ((cl (find-package :cl))
           (pkg (find-package :cl-user))
           (fresh (make-symbol "NEW"))
           (copy (uiop/package::unreify-symbol (uiop/package::reify-symbol fresh)))
           (encoded (uiop/package::reify-symbol 'reification-results pkg)))
      (list (uiop/package::reify-package cl)
            (eq cl (uiop/package::unreify-package (uiop/package::reify-package cl)))
            (eq :key (uiop/package::reify-symbol :key))
            (eq 'car (uiop/package::reify-symbol 'car))
            (svref encoded 0) (svref encoded 1)
            (eq 'reification-results (uiop/package::unreify-symbol encoded pkg))
            (eq 'reification-results
                (uiop/package::unreify-symbol (uiop/package::reify-symbol 'reification-results)))
            (symbol-name copy) (symbol-package copy) (eq copy fresh)))))

(defmacro host-reification () (list 'quote (reification-results)))

(defun round-trip ()
  (values (host-reification) (reification-results)))
