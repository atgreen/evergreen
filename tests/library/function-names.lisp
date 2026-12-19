;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Function names in FUNCTION-LAMBDA-EXPRESSION and in printed functions (eg2-zt7e.47).
(defun named-fn (x) x)
(defun (setf named-fn) (value x) (list value x))
(nth-value 2 (function-lambda-expression #'named-fn))
(nth-value 2 (function-lambda-expression #'(setf named-fn)))
(nth-value 2 (function-lambda-expression #'car))
(nth-value 2 (function-lambda-expression #'mapcar))
(prin1-to-string #'named-fn)
(prin1-to-string #'(setf named-fn))
(prin1-to-string #'car)
(format nil "~A" #'mapcar)
(defstruct named-struct slot)
(prin1-to-string #'named-struct-slot)
(nth-value 1 (function-lambda-expression #'named-fn))
