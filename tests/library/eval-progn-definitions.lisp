;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EVAL processes the subforms of a PROGN in order, so a variable that one
;;; defines is not undefined in the next.
(defun warned (form) (let ((warned nil)) (list (handler-bind ((warning (lambda (c) (setf warned t) (muffle-warning c)))) (eval form)) warned)))
(warned '(progn (defparameter *eval-parameter* 3) *eval-parameter*))
(warned '(progn (defvar *eval-variable* 4) *eval-variable*))
(warned '(progn (defconstant +eval-constant+ 5) +eval-constant+))
(warned '(progn (defparameter *eval-special* 1) (defun eval-special () *eval-special*) (let ((*eval-special* 2)) (eval-special))))
(warned '(locally (defparameter *eval-locally* 6) (list *eval-locally*)))
(warned '(progn (defparameter *eval-last* 7)))
(warned '(progn (defvar *eval-last-variable* 7)))
(warned '(progn (defconstant +eval-last+ 7)))
(warned '(defparameter *eval-alone* 8))
