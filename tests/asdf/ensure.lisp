;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defpackage :ensure-source (:use) (:export :item :inherited))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun reconcile-package (name old new)
    (let* ((pkg (uiop/package:ensure-package
                 name :nicknames (list old) :documentation "First"
                 :use '(:ensure-source) :intern '(:local) :export '(:public)))
           (public (find-symbol "PUBLIC" pkg))
           (before (list (eq pkg (find-package old)) (documentation pkg t)
                         (nth-value 1 (find-symbol "LOCAL" pkg))
                         (nth-value 1 (find-symbol "PUBLIC" pkg))
                         (nth-value 1 (find-symbol "INHERITED" pkg)))))
      (list before
            (eq pkg (uiop/package:ensure-package
                     name :nicknames (list new) :documentation "Second"
                     :import-from '((:ensure-source :item)) :export '(:item)))
            (find-package old) (eq pkg (find-package new))
            (documentation pkg t)
            (eq public (find-symbol "PUBLIC" pkg))
            (nth-value 1 (find-symbol "PUBLIC" pkg))
            (eq 'ensure-source:item (find-symbol "ITEM" pkg))
            (nth-value 1 (find-symbol "ITEM" pkg))
            (find-symbol "INHERITED" pkg) (package-use-list pkg)))))

(defmacro host-ensure ()
  (list 'quote (reconcile-package :host-pkg :host-old :host-new)))
(defun main ()
  (values (host-ensure) (reconcile-package :native-pkg :native-old :native-new)))
