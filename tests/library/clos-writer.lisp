;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A writer dispatches on its second argument. Exercise different layouts,
;;; new value types, class and method replacement, and a shared slot.
(progn (defclass writer-base () ((value :accessor writer-value))) (defclass writer-extra () ((pad :initform 99))) (defclass writer-sub (writer-extra writer-base) ()) t)
(defparameter *writer-a* (make-instance 'writer-base))
(defparameter *writer-b* (make-instance 'writer-sub))
(defun warm-writer (obj) (dotimes (i 5000) (setf (writer-value obj) i)) (writer-value obj))
(list (warm-writer *writer-a*) (setf (writer-value *writer-a*) :symbol) (writer-value *writer-a*) (warm-writer *writer-b*) (slot-value *writer-b* 'pad))
(list (setf (writer-value *writer-a*) nil) (writer-value *writer-a*) (writer-value *writer-b*))
(progn (defclass writer-base () ((before :initform 33) (value :accessor writer-value))) t)
(list (setf (writer-value *writer-a*) 12) (slot-value *writer-a* 'before) (writer-value *writer-a*) (writer-value *writer-b*))
(progn (defmethod (setf writer-value) (new (obj writer-base)) (setf (slot-value obj 'value) (list :new new))) t)
(list (setf (writer-value *writer-a*) 16) (writer-value *writer-a*))
(progn (defclass writer-shared () ((x :allocation :class :writer write-shared-x))) t)
(let ((a (make-instance 'writer-shared)) (b (make-instance 'writer-shared))) (dotimes (i 200) (write-shared-x i a)) (list (slot-value a 'x) (slot-value b 'x)))
