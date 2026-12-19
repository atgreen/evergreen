;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; serapeum's clos.lisp defines SLOT-VALUE-SAFE with a top-level long
;;; form of DEFSETF (&optional parameter, declaration) and COMPILE-FILEs
;;; it. The expander must serve later SETF forms in the same file and
;;; load from the FASL. tests/ports/run.sh expects LONG-DEFSETF-PASS.

(defpackage :long-defsetf-test (:use :cl))
(in-package :long-defsetf-test)

(defvar *source* "target/long-defsetf-source.lisp")
(defvar *fasl* "target/long-defsetf-source.fasl")
(with-open-file (out *source* :direction :output :if-exists :supersede)
  (write-string "(defpackage :long-defsetf-probe (:use :cl))
(in-package :long-defsetf-probe)
(defun getx (o) (car o))
(defsetf getx (o) (v) `(setf (car ,o) ,v))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defsetf getz (o) (v) `(setf (cdr ,o) ,v)))
(defun getz (o) (cdr o))
(defun slot-value-safe (instance slot-name &optional default)
  (declare (ignore default))
  (slot-value instance slot-name))
(defsetf slot-value-safe (instance slot-name &optional default) (value)
  (declare (ignore default))
  `(setf (slot-value ,instance ,slot-name) ,value))
(defclass box () ((v :initform 0)))
(defun pair-ref (p &key (side :left)) (if (eq side :left) (car p) (cdr p)))
(defsetf pair-ref (p &key (side :left)) (new)
  \"Store NEW on one SIDE of P.\"
  (return-from pair-ref `(if (eq ,side :left) (setf (car ,p) ,new) (setf (cdr ,p) ,new))))
(defun probe ()
  (let ((c (cons 1 2)) (b (make-instance 'box)) (p (cons :a :b)))
    (setf (getx c) 10) (setf (getz c) 20)
    (setf (slot-value-safe b 'v) 5) (incf (slot-value-safe b 'v nil))
    (setf (pair-ref p :side :right) :z) (setf (pair-ref p) :y)
    (list c (slot-value b 'v) p)))
" out))
(defvar *expected* "((10 . 20) 6 (:Y . :Z))")
(defvar *failures* 0)
(defun check (name actual)
  (unless (equal (prin1-to-string actual) *expected*)
    (incf *failures*)
    (format t "FAIL ~A: ~S~%" name actual)))

(load *source*)
(check "load" (funcall (find-symbol "PROBE" "LONG-DEFSETF-PROBE")))
(compile-file *source* :output-file (merge-pathnames *fasl*))
(delete-package "LONG-DEFSETF-PROBE")
(load *fasl*)
(check "fasl" (funcall (find-symbol "PROBE" "LONG-DEFSETF-PROBE")))
(delete-file *source*)
(delete-file *fasl*)
(format t (if (zerop *failures*) "LONG-DEFSETF-PASS~%" "LONG-DEFSETF-FAIL ~D~%") *failures*)
