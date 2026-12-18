;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; FBOUNDP is true of functions, macros and special operators (CLHS
;;; FBOUNDP), including standard functions the library implements, and
;;; of SETF functions; false of undefined and removed names.
(progn (defun fb-fn () 1) (defmacro fb-macro () 2) (defun (setf fb-place) (v) v) t)
(mapcar (lambda (name) (and (fboundp name) t))
        '(car print-object make-instance format fb-fn fb-macro when loop if let
          (setf fb-place) fb-undefined (setf fb-undefined)))
(progn (fmakunbound 'fb-fn) (list (fboundp 'fb-fn) (and (fboundp 'fb-macro) t)))
(handler-case (fboundp 42) (type-error () :type-error))
