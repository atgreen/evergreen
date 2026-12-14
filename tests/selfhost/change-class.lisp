;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defparameter *runs* 0)
(defclass old ()
  ((id :initarg :id) (empty) (lost :initform 5)
   (shared :allocation :class :initform 17)))
(defclass new ()
  ((added :initform (incf *runs*) :initarg :added)
   (empty :initform 42)
   (id :initarg :id :initarg :alias)
   (shared :initform 23)
   (common :allocation :class :initform 19 :initarg :common)))
(defmethod describe-state ((x old)) :old)
(defmethod describe-state ((x new)) :new)
(defun main ()
  (let* ((x (make-instance 'old :id 10)) (alias x) (other (make-instance 'new)))
    (values
     (describe-state alias)
     (eq (change-class x (find-class 'new) :common 27) alias)
     (describe-state alias)
     (slot-value x 'id) (slot-boundp x 'empty) (slot-exists-p x 'lost)
     (slot-value x 'shared) (slot-value other 'common)
     (slot-value x 'added)
     (eq (apply 'reinitialize-instance x '(:alias nil :id 4)) alias)
     (slot-value x 'id) (slot-boundp x 'empty) *runs*
     (eq (change-class x 'old :id 32) alias)
     (slot-value x 'id) (slot-value x 'lost)
     (describe-state alias) *runs*)))
