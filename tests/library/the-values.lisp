;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; THE with a VALUES type, as serapeum's files.lisp writes
;;; (the (values pathname &optional) ...). The primary value is checked
;;; against the first type when it is required.
(defun the-path (x) (the (values pathname &optional) x))
(the-path #p"/tmp/x")
(multiple-value-list (funcall (compile nil '(lambda (x) (the (values integer string) (values x "s")))) 3))
(funcall (compile nil '(lambda (x) (the (values) x))) 1)
(funcall (compile nil '(lambda (x) (the (values &optional fixnum) x))) 2)
(funcall (compile nil '(lambda (x) (the (values (integer 0 5) &rest t) x))) 4)
(handler-case (funcall (compile nil '(lambda (x) (declare (optimize (safety 1))) (the (values (integer 0 5)) x))) 9) (type-error () :type-error))
