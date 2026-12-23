;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :loop-source (:use :cl) (:export :one :two))
(in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun drivers ()
    (let ((table (make-hash-table)) (calls 0))
      (setf (gethash 1 table) 10)
      (setf (gethash 2 table) 20)
      (list
       (loop for i from 1 to 3 and j = 10 then i collect (list i j))
       (loop for i from 1 to (progn (setf calls (+ calls 1)) 10) by 3 finally (return i))
       calls
       (loop for i downfrom 4 above 1 sum i)
       (loop for i below 0 finally (return i))
       (loop for i from 0 when (= i 2) do (loop-finish) finally (return i))
       (loop for i below 3 for j = i then (+ i j) collect j)
       (loop for i below 5 for x in (quote (a b)) finally (return i))
       (loop for x in '(1 2 3) for y = (+ x 1) collect y)
       (loop for i from 1 for x in '(1 2 3) when (eq i 2) return x)
       (loop for x across "abc" count x)
       (loop repeat 3 collect :item)
       (loop for x in '(1 2 3) collect (if (eq x 3) (loop-finish) x))
       (loop for x in '(3 1 5) minimize x into lo maximize x into hi
             finally (return (list lo hi)))
       (loop for i from 1 to 2 append (list i) nconc (list (+ i 10)))
       (loop with n of-type fixnum for i below 6
             do (if (= i 3) (loop-finish) (incf n i))
             finally (return n))
       (loop for k being the hash-keys of table using (hash-value v) sum (+ k v))
       (loop for s being the external-symbols of :loop-source count s)
       (loop for s being the present-symbols of :loop-source count s)
       (loop for s being the symbols in :loop-source
             for status = (nth-value 1 (find-symbol (symbol-name s) :loop-source))
             when (eq status :external) count s)))))

(defmacro host-drivers () (list 'quote (drivers)))
(defun main () (values (host-drivers) (drivers)))
