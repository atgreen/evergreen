;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(declaim (special *calls*))

(defun next-default ()
  (setf *calls* (+ *calls* 1)))

(define-condition ancestor (error)
  ((shared :initarg :original :reader read-shared :initform 8)
   (a :initarg :both :reader first-value)
   (b :initarg :both :reader second-value)
   (optional :accessor optional-value))
  (:default-initargs :both (next-default) :original 10)
  (:report "ancestor"))

(define-condition left-branch (ancestor) ())
(define-condition right-branch (ancestor)
  ((shared :initarg :alias :initarg :alternate :reader read-alias))
  (:default-initargs :original 20)
  (:report (lambda (c s) (format s "right ~D" (read-shared c)))))
(define-condition diamond (left-branch right-branch) ())

(defclass empty-box () ((item :accessor box-item)))
(defclass default-box (empty-box) ())
(defmethod slot-unbound (class (object default-box) name)
  (if (eq name 'item) (values 42 :extra) (call-next-method)))

(defun missing-value (object reader)
  (handler-case (funcall reader object)
    ((and cell-error unbound-slot) (c)
      (list (eq object (unbound-slot-instance c)) (cell-error-name c)))))

(defun unbound-slots ()
  (let* ((*calls* 0) (c (make-condition 'diamond)) (box (make-instance 'empty-box))
         (fallback (make-instance 'default-box)))
    (values (missing-value c #'optional-value)
            (missing-value c (lambda (obj) (slot-value obj 'optional)))
            (missing-value box #'box-item)
            (multiple-value-list (slot-value fallback 'item))
            (slot-boundp fallback 'item))))

(defun main ()
  (let* ((*calls* 0)
         (x (make-condition 'diamond))
         (y (make-condition 'diamond :alias 35 :original 45 :both nil))
         (z (make-condition 'diamond :alternate nil :alias 66 :both 7)))
    (values (read-shared x) (read-alias x) (first-value x) (second-value x)
            (read-alias y) (read-shared z) (first-value y) (second-value z)
            *calls* (slot-boundp x 'optional) (setf (optional-value x) nil)
            (slot-boundp x 'optional) (setf (slot-value x 'optional) 13)
            (optional-value x) (eq x (slot-makunbound x 'optional))
            (slot-boundp x 'optional)
            (slot-value y 'shared) (typep z 'left-branch) (typep z 'right-branch))))

(defun inherited-report ()
  (let ((*calls* 0)) (error 'diamond)))

;; A compile-time definition may refer to other compile-time classes.
;; Neither the reader nor the report belongs in the native unit.
(eval-when (:compile-toplevel)
  (define-condition transient-base () ((value :reader temporary-value)))
  (define-condition transient (transient-base) ()
    (:report (lambda (c s) (compile-only-report c s)))))

(define-condition storage-test ()
  ((item :allocation :instance :writer put-item :reader get-item)))

(defun pressure ()
  (let ((c (make-condition 'storage-test)))
    (dotimes (i 1000)
      (put-item (list i) c))
    (get-item c)))

(define-condition dynamic-default ()
  ((value :initform *calls* :reader dynamic-value)
   (key :initarg :key :reader dynamic-key))
  (:default-initargs :key (+ *calls* 1))
  (:report (lambda (c stream) (format stream "~D at ~D" (dynamic-value c) *calls*))))

(define-condition derived-default (dynamic-default) ())

(defun dynamic-report ()
  (let ((c (let ((*calls* 8)) (make-condition 'derived-default))))
    (let ((*calls* 10))
      (if (eq (dynamic-key c) 9) (error c)))))
