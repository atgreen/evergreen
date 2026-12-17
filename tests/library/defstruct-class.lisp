;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A DEFSTRUCT names a class at once: FIND-CLASS finds it before any
;;; instance or method has used it (eg2-1odt).
(progn (defstruct dc-a a) (defstruct (dc-b (:include dc-a)) b) t)
(list (class-name (find-class 'dc-a)) (class-name (find-class 'dc-b))
      (mapcar #'class-name (remove-if-not (lambda (c) (member (class-name c) '(dc-a dc-b)))
                                          (list (find-class 'dc-a) (find-class 'dc-b))))
      (class-name (class-of (find-class 'dc-b)))
      (eq (find-class 'dc-a) (class-of (make-dc-a)))
      (subtypep (find-class 'dc-b) (find-class 'dc-a))
      (find-class 'dc-no-such-structure nil))
