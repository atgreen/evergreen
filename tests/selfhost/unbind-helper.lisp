;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :execute)
  (defun cached (x) (+ x 1))
  (defun (setf cached) (v x) (+ v x))
  (defun caller () (cached 10)))
(defmacro unbind-helper ()
  (let ((old (fdefinition 'cached)))
    (list 'quote
          (list (fmakunbound 'cached)
                (handler-case (fdefinition 'cached)
                  (undefined-function () :gone))
                (funcall old 5)
                (funcall (fdefinition '(setf cached)) 2 7)
                (fmakunbound '(setf cached))
                (fmakunbound 'unknown)))))
(defparameter *before* (unbind-helper))
(eval-when (:compile-toplevel :execute) (defun cached (x) (+ x 2)))
(defmacro after-rebind () (caller))
(defun main () (values *before* (after-rebind)))
