;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Distinguish all three expansion paths by their arithmetic.
(defun combine (x y) (+ x y))
(define-compiler-macro combine (x y) (list '- x y))

(defun main (x)
  (declare (notinline combine))
  (combine x 1))

(defun rewritten (x)
  (funcall #'combine x 1))

(defun scoped (x)
  (+ (locally (declare (notinline combine)) (combine x 1))
     (combine x 1)))

(macrolet ((local (x) (list '+ x 4)))
  (eval-when (:load-toplevel)
    (defun through-top-level (x) (local x))))

(defun shadow-expansion (x)
  (symbol-macrolet ((y 11))
    (macrolet ((combine (x y) (list 'values x y)))
      (combine (let* ((y (+ y x)) (z y)) z) y))))

(defun phases ()
  (eval-when (:compile-toplevel) (missing))
  (eval-when (:execute) (values 1 2)))
