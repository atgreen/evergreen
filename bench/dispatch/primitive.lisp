;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Run with target/release/egcl < bench/dispatch/primitive.lisp
;;;; or sbcl --no-sysinit --no-userinit --script bench/dispatch/primitive.lisp
;;;; Each timed call makes 120,000 dispatches across six receiver types.
(in-package :cl-user)
(defgeneric classify-value (x))
(defmethod classify-value ((x t)) 1)
(defmethod classify-value ((x sequence)) 2)
(defmethod classify-value ((x list)) 3)
(defmethod classify-value ((x string)) 4)
(defmethod classify-value ((x symbol)) 5)
(defmethod classify-value ((x number)) 6)
(defmethod classify-value ((x integer)) 7)
(defun mixed-values (n)
  (let ((total 0))
    (dotimes (i n)
      (dolist (x '(42 1.5d0 "hello" (a b) :name #\a)) (incf total (classify-value x))))
    (unless (= total (* 26 n)) (error "Wrong method"))
    total))
(mixed-values 100000)
(dotimes (i 5) (time (mixed-values 20000)))
