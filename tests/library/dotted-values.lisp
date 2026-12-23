;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun check-tail (xs) (handler-case (values-list xs) (type-error (c) (list (type-error-datum c) (type-error-expected-type c)))))
(check-tail '(a . d))
(check-tail (nconc (make-list 32) 0))
(check-tail (nconc (make-list 33) :a))
(check-tail (nconc (make-list 65) "bad"))
(multiple-value-list (check-tail '(1 2 3 4)))
