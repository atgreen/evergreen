;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defclass tagged-method (standard-method) ((tag :accessor method-tag :initform :ready))) t)
(progn (defgeneric tagged-call (x) (:method-class tagged-method) (:method ((x t)) :default)) t)
(progn (defmethod tagged-call ((x integer)) (list :integer (call-next-method))) t)
(list (tagged-call 'x) (tagged-call 1))
(loop for type in '(t integer) for m = (find-method #'tagged-call nil (list (find-class type))) collect (list (class-name (class-of m)) (method-tag m) (method-qualifiers m)))
(let ((m (find-method #'tagged-call nil (list (find-class 'integer))))) (setf (method-tag m) :saved) (remove-method #'tagged-call m) (let ((before (tagged-call 1))) (add-method #'tagged-call m) (list before (tagged-call 1) (method-tag m))))
(progn (ensure-generic-function 'tagged-other :lambda-list '(x) :method-class (find-class 'tagged-method)) t)
(progn (defmethod tagged-other ((x t)) x) (method-tag (find-method #'tagged-other nil (list (find-class t)))))
