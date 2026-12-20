;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Inherited names, a local shadow and a re-export through a second parent.
(progn (defpackage :snap-parent (:use) (:export :shared :masked :λ)) (defpackage :snap-other (:use :snap-parent) (:export :shared)) (defpackage :snap-child (:use :snap-parent :snap-other) (:shadow :masked) (:export :local)) t)
(let ((seen nil)) (do-symbols (s :snap-child) (pushnew (symbol-name s) seen :test #'equal)) (sort seen #'string<))
(let ((seen nil)) (do-external-symbols (s :snap-child) (push (symbol-name s) seen)) (sort seen #'string<))
(let ((seen nil)) (with-package-iterator (next :snap-child :external :internal :inherited) (loop (multiple-value-bind (more s status pkg) (next) (unless more (return)) (pushnew (list (symbol-name s) status (eq pkg (find-package :snap-child)) (eq s (find-symbol (symbol-name s) pkg))) seen :test #'equal)))) (sort seen #'string< :key #'car))
(let ((pkg (make-package "SNAP-REMOVE" :use nil)) (n 0)) (dotimes (i 90) (intern (write-to-string i) pkg)) (do-symbols (s pkg) (when (unintern s pkg) (incf n))) (list n (do-symbols (s pkg) (return t)) (delete-package pkg)))
(let ((found nil)) (do-external-symbols (s :keyword) (when (eq s :snap-child) (setf found t))) found)
