;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Class redefinition (CLHS 4.3.6.1): a slot shared in the old class and
;;; local in the new one keeps its value; a local slot that becomes shared
;;; takes the shared value (eg2-zt7e.67). Readers, constant-name SLOT-VALUE
;;; and SETF SLOT-VALUE sites cache offsets again after a redefinition and
;;; still update obsolete instances, also when the slot moves or an
;;; UPDATE-INSTANCE-FOR-REDEFINED-CLASS method is added later.
(progn (defclass rs-a () ((s :allocation :class :initform 1 :accessor rs-a-s) (l :initform 2))) (defvar *rs-a* (make-instance 'rs-a)) (setf (slot-value *rs-a* 's) 42) t)
(progn (defclass rs-a () ((s :initform 3 :accessor rs-a-s) (l :initform 2))) t)
(list (slot-value *rs-a* 's) (rs-a-s *rs-a*) (slot-value (make-instance 'rs-a) 's))
(progn (defclass rs-a () ((s :allocation :class :initform 9 :accessor rs-a-s) (l :initform 2))) t)
(list (slot-value *rs-a* 's) (slot-value (make-instance 'rs-a) 's) (slot-value *rs-a* 'l))
(progn (defclass rs-b () ((x :initarg :x :accessor rs-b-x) (y :initarg :y :accessor rs-b-y))) (defvar *rs-b1* (make-instance 'rs-b :x 1 :y 2)) t)
(progn (defun rs-sum (o) (+ (rs-b-x o) (rs-b-y o) (slot-value o 'x))) (defun rs-set (o v) (setf (slot-value o 'y) v)) (loop repeat 100 do (rs-sum *rs-b1*) (rs-set *rs-b1* 2)) t)
(progn (defclass rs-b () ((x :initarg :x :accessor rs-b-x) (y :initarg :y :accessor rs-b-y) (z :initform 0))) (defvar *rs-b2* (make-instance 'rs-b :x 10 :y 20)) t)
(list (loop repeat 100 sum (rs-sum *rs-b2*)) (rs-sum *rs-b1*) (loop repeat 100 sum (rs-sum *rs-b1*)) (slot-value *rs-b1* 'z))
(progn (defvar *rs-b3* (make-instance 'rs-b :x 5 :y 6)) (defclass rs-b () ((y :initarg :y :accessor rs-b-y) (x :initarg :x :accessor rs-b-x))) t)
(list (loop repeat 100 sum (rs-sum *rs-b2*)) (rs-sum *rs-b3*) (progn (rs-set *rs-b3* 7) (rs-b-y *rs-b3*)) (slot-exists-p *rs-b3* 'z))
(progn (defclass rs-c () ((v :initarg :v :accessor rs-c-v))) (defvar *rs-c1* (make-instance 'rs-c :v 1)) (defclass rs-c () ((v :initarg :v :accessor rs-c-v) (w :initform 0))) (defvar *rs-c2* (make-instance 'rs-c :v 2)) (loop repeat 100 do (rs-c-v *rs-c2*)) t)
(progn (defmethod update-instance-for-redefined-class :after ((o rs-c) added discarded plist &rest initargs) (declare (ignore added discarded plist initargs)) (setf (slot-value o 'v) :updated)) t)
(list (rs-c-v *rs-c2*) (rs-c-v *rs-c1*) (slot-value *rs-c1* 'w))
(progn (defclass rs-p () ((k :initarg :k) (n :initform 0))) (defclass rs-q () ((n :initform 0) (k :initarg :k :allocation :class))) (defstruct rs-s (n 0)) (defun rs-bump (o) (setf (slot-value o 'n) (1+ (slot-value o 'n)))) t)
(let ((p (make-instance 'rs-p)) (q (make-instance 'rs-q)) (s (make-rs-s))) (dotimes (i 50) (rs-bump p) (rs-bump q) (rs-bump s)) (list (slot-value p 'n) (slot-value q 'n) (rs-s-n s)))
(let ((objects (list (make-instance 'rs-p) (make-instance 'rs-q :k 1)))) (dolist (o objects) (setf (slot-value o 'k) 5)) (list (slot-value (first objects) 'k) (slot-value (make-instance 'rs-q) 'k)))
(progn (defclass rs-m () ()) (defmethod slot-missing (class (o rs-m) name op &optional new) (list op name new)) (defun rs-put (o) (setf (slot-value o 'n) 3)) t)
(list (rs-put (make-instance 'rs-m)) (rs-put (make-instance 'rs-p)))
