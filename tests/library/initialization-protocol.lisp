;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SHARED-INITIALIZE in MAKE-INSTANCE and REINITIALIZE-INSTANCE, with its
;;; methods' keywords valid initargs (ironclad's HMAC takes :KEY so);
;;; REINITIALIZE-INSTANCE methods on structure classes (ironclad's
;;; digests); ~@[ inside ~@<...~:> (UIOP's compile warnings); and
;;; DEFPACKAGE exporting NIL (closer-mop's C2CL).
(progn (defclass ip-hm () ((a :initarg :a :initform 0 :reader ip-a) (k :initform nil :reader ip-k))) nil)
(progn (defmethod shared-initialize :after ((m ip-hm) slot-names &rest initargs &key key &allow-other-keys) (declare (ignore slot-names initargs)) (when key (setf (slot-value m 'k) (list :got key)))) nil)
(progn (defclass ip-si () ((y :initarg :y :reader ip-y) (z :initform 3 :reader ip-z))) nil)
(progn (defmethod shared-initialize ((o ip-si) slot-names &rest args &key (y 0)) (apply #'call-next-method o slot-names :y (* 10 y) args)) nil)
(progn (defclass ip-plain () ((x :initarg :x :initform 5 :reader ip-x))) nil)
(list (let ((m (make-instance 'ip-hm :a 1 :key 9))) (list (ip-a m) (ip-k m))) (let ((m (make-instance 'ip-hm))) (list (ip-a m) (ip-k m))) (let ((m (make-instance 'ip-hm :a 2))) (reinitialize-instance m :key 4) (list (ip-a m) (ip-k m))))
(list (handler-case (make-instance 'ip-plain :bogus 1) (error () :rejected)) (ip-x (make-instance 'ip-plain)) (let ((o (make-instance 'ip-si :y 2))) (list (ip-y o) (ip-z o))))
(progn (defstruct ip-digest (n 0)) nil)
(progn (defmethod reinitialize-instance ((d ip-digest) &rest initargs) (declare (ignore initargs)) (setf (ip-digest-n d) 0) d) nil)
(ip-digest-n (reinitialize-instance (make-ip-digest :n 5)))
(list (format nil "~@<~A~@[ while ~?~]~@:>" "d" "c ~A" (list 2)) (format nil "~@<~A~@[ while ~?~]~@:>" "d" nil nil) (format nil "~@<~@[x~A~]~@:>" 5))
(progn (defpackage :ip-reexport (:use) (:import-from :cl "NIL" "T" "CAR") (:export "NIL" "T" "CAR")) (defpackage :ip-user (:use :ip-reexport)) (list (nth-value 1 (find-symbol "NIL" :ip-reexport)) (eq (find-symbol "NIL" :ip-user) nil)))
;; Slot aliases and repeated keywords use the leftmost supplied value.
(progn (defclass ip-names () ((v :initarg :first :initarg :second :reader ip-value))
         (:default-initargs :first :default)) nil)
(list (ip-value (make-instance 'ip-names :second nil :first 2))
      (ip-value (make-instance 'ip-names :first 3 :first 4))
      (ip-value (make-instance 'ip-names :second 5))
      (ip-value (make-instance 'ip-names)))
