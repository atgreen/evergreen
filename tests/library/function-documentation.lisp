;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun doc-test (x) "Doc." x)
(list (documentation 'doc-test 'function) (documentation #'doc-test t) (documentation #'doc-test 'function))
(setf (documentation 'doc-test 'function) "New.")
(documentation #'doc-test t)
(defparameter *saved-test* #'doc-test)
(defun doc-test (x) "Second." (1+ x))
(list (documentation 'doc-test 'function) (documentation *saved-test* t))
(defun (setf doc-test) (x y) (declare (ignore y)) "Writer." x)
(list (documentation '(setf doc-test) 'function) (documentation #'(setf doc-test) t))
(let ((v 1)) (defun local-doc () "Local." v))
(list (documentation #'local-doc t) (local-doc))
(defun doc-test () "Result.")
(list (documentation #'doc-test t) (doc-test))
