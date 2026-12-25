;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A single resolved parent can supply every visible name, including NIL.
(let ((p (make-package "USE-EMPTY" :use nil))) (use-package '(:cl :common-lisp) p) (list (multiple-value-list (find-symbol "NIL" p)) (eq (find-symbol "CAR" p) 'car) (length (package-use-list p)) (not (null (member p (package-used-by-list :cl)))) (unuse-package :cl p) (nth-value 1 (find-symbol "CAR" p))))
(dolist (name '("USE-LEFT" "USE-RIGHT")) (let ((p (make-package name :use nil))) (export (intern "X" p) p)))
;;; Two new parents can conflict even when the child starts empty.
(let ((p (make-package "USE-MULTI" :use nil))) (handler-case (use-package '("USE-LEFT" "USE-RIGHT") p) (package-error () :conflict)))
;;; Existing inherited and present names both require conflict checks.
(let ((p (make-package "USE-INHERITED" :use '("USE-LEFT")))) (handler-case (use-package "USE-RIGHT" p) (package-error () (list :conflict (eq (find-symbol "X" p) (find-symbol "X" "USE-LEFT"))))))
(let* ((p (make-package "USE-PRESENT" :use nil)) (x (intern "X" p))) (list (handler-case (use-package "USE-LEFT" p) (package-error () :conflict)) (shadow "X" p) (use-package "USE-LEFT" p) (eq x (find-symbol "X" p))))
(let ((p (make-package "USE-MISSING" :use nil))) (handler-case (use-package "USE-ABSENT" p) (package-error () (list :missing (package-use-list p)))))
