;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun join-text (parts) (apply #'concatenate 'string parts))
(defun join-slow (parts) (declare (notinline concatenate)) (apply #'concatenate 'string parts))
(defun join-bits (parts) (funcall #'apply #'concatenate 'bit-vector parts))
(defun join-list (parts) (apply 'concatenate 'list parts))
(join-text nil)
(join-text (list "a" '(#\b #\c) "λ"))
(join-bits (list #*01 '(1 0) #*11))
(join-list (list '(a b) #(c d)))
(let ((n 0) (s (copy-seq "abc"))) (let ((r (apply #'concatenate 'string (progn (incf n) (list s))))) (setf (char r 0) #\x) (list n r s)))
(loop for n in '(0 1 2 31 32 33 64) collect (let ((parts (make-list n :initial-element "xy"))) (equal (join-text parts) (join-slow parts))))
(let* ((parts (list "a" "b")) (rest (cdr parts))) (list (join-text parts) parts (eq rest (cdr parts))))
(let ((spec 'string)) (apply #'concatenate spec (list "left" "right")))
(apply #'concatenate '(string 3) (list "a" "bc"))
(apply #'concatenate 'string "prefix" (list "a" "b"))
(handler-case (join-text (cons "x" 42)) (type-error () :rejected))
