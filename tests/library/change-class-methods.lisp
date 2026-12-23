;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defclass from-class () ((v :initarg :v))) (defclass to-class () (v (n :initarg :n))) t)
(typep #'change-class 'generic-function)
(progn (defmethod change-class :before ((old from-class) (new standard-class) &rest args) (declare (ignore args)) (setf (slot-value old 'v) 2)) t)
(progn (defmethod change-class ((old from-class) (new (eql (find-class 'to-class))) &rest args) (declare (ignore args)) (incf (slot-value old 'v)) (call-next-method)) t)
(progn (defmethod change-class :after ((old from-class) (new standard-class) &rest args) (declare (ignore args)) (incf (slot-value old 'v) 10)) t)
(loop for target in (list 'to-class (find-class 'to-class)) for x = (make-instance 'from-class :v 0) collect (list (eq x (change-class x target :n 42)) (slot-value x 'v) (slot-value x 'n)))
(progn (defclass shared-init () ((x :allocation :class :initform 21))) t)
(let* ((c (find-class 'shared-init)) (a (allocate-instance c)) (b (allocate-instance c))) (slot-makunbound a 'x) (shared-initialize a '(x)) (slot-value b 'x))
(progn (defclass limited-writer () ((field :writer write-limited-field))) t)
(handler-case (funcall 'write-limited-field 1 (make-instance 'limited-writer) :extra) (program-error () :wrong-count))
