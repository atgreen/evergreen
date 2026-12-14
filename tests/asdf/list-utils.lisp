;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun list-probe ()
    (list (uiop/utility:length=n-p nil 0)
          (uiop/utility:length=n-p '(1 2) 2)
          (uiop/utility:length=n-p '(1 . 2) 1)
          (uiop/utility:length=n-p '(1 2 3) 2)
          (uiop/utility:length=n-p '(1) 2)
          (handler-case (uiop/utility:length=n-p nil -1) (type-error () :negative))
          (uiop/utility:ensure-list :item)
          (uiop/utility:remove-plist-key :a '(:a 1 :b 2 :a 3))
          (uiop/utility:remove-plist-keys '(:a :c) '(:a 1 :b 2 :c 3)))))
(defmacro host-lists () (list 'quote (list-probe)))
(defun main () (values (host-lists) (list-probe)))
