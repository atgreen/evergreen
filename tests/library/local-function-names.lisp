;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(flet ((nil () :nil) (t () :t) (:keyword () :key)) (list (nil) (t) (funcall #':keyword)))
(labels ((:one () 1) (:two () (1+ (:one)))) (funcall #':two))
(let ((fn #'list)) (flet ((nil (&rest args) (cons :nil args))) (list (funcall #'nil 1) (funcall fn 2))))
(macrolet ((nil () :nil)) (nil))
(let ((&optional 1) (&key 2) (&rest 3)) (list &optional &key &rest))
(let* ((&allow-other-keys 12) (&aux (1+ &allow-other-keys))) &aux)
(typecase 4 (t :yes) (otherwise :no))
(destructuring-bind (&whole (first . tail) a . b) '(1 . 3) (list first tail a b))
