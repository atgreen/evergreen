;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Read the complete UIOP/PACKAGE bootstrap section in EGCL's target
;;; world. Only the initial package declarations run in this reader test.
(load "compiler/bootstrap/world.lisp")
(load "compiler/bootstrap/literals.lisp")
(load "compiler/bootstrap/reader.lisp")
(load "compiler/bootstrap/expand.lisp")
(load "compiler/bootstrap/environment.lisp")
(load "compiler/bootstrap/places.lisp")
(load "compiler/bootstrap/cltl2.lisp")
(in-package #:egcl.xc)

(let* ((w (make-world :features '(:egcl :common-lisp :unix :linux :x86-64 :64-bit :little-endian)))
       (s (new-session w)))
  (with-open-file (input "lisp/asdf.lisp" :external-format :utf-8)
    (dolist (name '("DEFPACKAGE" "IN-PACKAGE"))
      (let ((form (read-target w input)))
        (assert (eq (car form) (standard-name s name)))
        (assert (eq (second form) :uiop/package))
        (process-top-level s form)))
    (let ((define (target-symbol w "UIOP/PACKAGE" "DEFINE-PACKAGE"))
          (call (target-symbol w "UIOP/PACKAGE" "SYMBOL-CALL"))
          (found nil) (macro nil))
      (loop for form = (read-target w input) for count from 1
            until (eq (car form) define)
            do (loop for sub in (if (eq (car form) (standard-name s "EVAL-WHEN"))
                                    (cddr form) (list form))
                     when (consp sub) do
                 (when (and (eq (car sub) (standard-name s "DEFUN")) (eq (second sub) call))
                   (assert (eq (third (third sub)) '&rest))
                   (setf found t))
                 (when (and (eq (car sub) (standard-name s "DEFMACRO")) (eq (second sub) define))
                   (setf macro t)))
            finally (assert (and found macro (eq (second form) :uiop/package*)))
                    (format t "EGCL read UIOP/PACKAGE through DEFINE-PACKAGE (~D forms).~%" (+ 2 count))))))
