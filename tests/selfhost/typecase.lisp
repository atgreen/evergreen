;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defmacro host-kind (x)
  (typecase x
    (integer :integer)
    (ratio :ratio)
    (symbol :symbol)
    (otherwise :other)))

(defun classify (value)
  (typecase value
    ((integer 0 9) (values :digit value))
    (integer :integer)
    (ratio :ratio)
    (simple-string :text)
    (cons :pair)
    (symbol :symbol)
    (otherwise :other)))

(defmacro short-form-p (form)
  (typep form '(or null (cons t null) (cons t (cons t null)))))

(defmacro keyword-present (x)
  (if (member x lambda-list-keywords) t nil))

(defun pairs ()
  (let ((hits 0))
    (list (keyword-present &environment)
          (loop for x in '(&optional &rest &key &allow-other-keys &aux &body &whole &environment ordinary)
                collect (if (member x lambda-list-keywords) t nil))
          (short-form-p (a b)) (short-form-p (a b c))
          (loop for x in '(nil 3 (1) (1 . 2) (1 2) (1 2 3) ("a" 2))
                collect (list (typep (progn (incf hits) x) '(cons integer (cons t null)))
                              (typep x '(cons * integer))
                              (typep x '(cons string))
                              (typep x '(cons))))
          hits)))

(defun joined (bad)
  (let* ((x (list 1)) (y (cons 2 :old))
         (result (nconc nil x nil y nil :end)))
    (make-array 8192)
    (list result (eq result x) (eq (cdr result) y)
          (nconc) (nconc :alone)
          (handler-case (nconc bad (list 1)) (type-error () :bad)))))

(defun main ()
  (let ((hits 0))
    (values (joined 2) (pairs) (host-kind 8) (host-kind sym) (host-kind (a))
            (loop for x in '(5 23 "abc" (foo) nil #\a)
                  collect (multiple-value-list (classify x)))
            (typecase (progn (incf hits) 1) (string :wrong))
            (typecase (progn (incf hits) 2) (integer) (t :wrong))
            (typecase (progn (incf hits) 3))
            hits (etypecase 4 (integer :ok)))))
