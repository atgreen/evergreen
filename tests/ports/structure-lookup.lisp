;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The order of the same TYPE-OF calls must not affect allocation.
(defpackage :structure-lookup-test (:use :cl))
(in-package :structure-lookup-test)
(defstruct s0)
(defstruct s1)
(defstruct s2)
(defstruct s3)
(defstruct s4)
(defstruct s5)
(defstruct s6)
(defstruct s7)
(defstruct s8)

(defun lookup-bytes (objects rounds repeats)
  (let ((start (egcl-prim:clock 5)))
    (dotimes (i rounds)
      (dolist (object objects)
        (dotimes (j repeats)
          (unless (symbolp (type-of object)) (error "Expected a structure name")))))
    (- (egcl-prim:clock 5) start)))

(let ((objects (list (make-s0) (make-s1) (make-s2) (make-s3) (make-s4)
                     (make-s5) (make-s6) (make-s7) (make-s8))))
  (assert (equal (mapcar #'type-of objects) '(s0 s1 s2 s3 s4 s5 s6 s7 s8)))
  (lookup-bytes objects 10 1)
  (let ((grouped (lookup-bytes objects 1 100))
        (rotating (lookup-bytes objects 100 1)))
    (unless (= grouped rotating)
      (error "Grouped lookups allocated ~D bytes, rotating allocated ~D" grouped rotating))))
(format t "~&STRUCTURE-LOOKUP-PASS~%")
