;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass resource () ((name :initarg :name :accessor label-of)))
  (define-condition missing-resource (error)
    ((requested :initarg :requested :accessor label-of)))
  (define-condition expired-resource (missing-resource) ())
  (defun read-labels ()
    (let ((x (make-instance 'resource :name "a"))
          (y (make-condition 'expired-resource :requested "b")))
      (list (label-of x) (label-of y)
            (setf (label-of x) "c") (setf (label-of y) "d")
            (label-of x) (label-of y)))))
(defmacro compile-labels () (list 'quote (read-labels)))
(defun main () (values (compile-labels) (read-labels)))
