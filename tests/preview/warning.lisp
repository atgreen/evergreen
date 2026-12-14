;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(define-condition notice (simple-condition style-warning) ())
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun muted ()
    (let ((seen nil))
      (handler-bind ((warning (lambda (c) (setf seen t) (muffle-warning c))))
        (list (warn 'notice :format-control "Hidden") seen)))))
(defmacro host-muted () (list 'quote (muted)))
(defun main ()
  (values (host-muted) (muted)
          (warn "Count ~D" 42)
          (handler-case (warn 'type-error) (type-error () :rejected))))
