;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((name (gensym))) (list (eq name (eval `(deftype ,name (&optional x) `(integer 0 ,x)))) (typep 0 name) (typep 3 (list name 2)) (multiple-value-list (subtypep name 'unsigned-byte))))
(let ((name (gensym))) (eval `(deftype ,name (&key a b) `(integer ,a ,b))) (list (typep 5 name) (typep 5 (list name :b 4)) (typep 5 (list name :a 5))))
(let ((name (gensym))) (eval `(let ((end 4)) (deftype ,name (&optional (limit end)) `(integer 0 ,limit)))) (list (typep 4 name) (typep 5 name)))
(let ((name (gensym))) (eval `(deftype ,name () (return-from ,name 'integer))) (multiple-value-list (subtypep name 'integer)))
(defun install-derived-range (low) (deftype derived-range (&optional (high 10)) `(integer ,low ,high)))
(install-derived-range 3)
(list (typep 2 'derived-range) (typep 3 'derived-range) (typep 9 '(derived-range 8)))
