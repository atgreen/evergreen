;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Inherited names, a local shadow and a re-export through a second parent.
(progn (defpackage :snap-parent (:use) (:export :shared :masked :λ)) (defpackage :snap-other (:use :snap-parent) (:export :shared)) (defpackage :snap-child (:use :snap-parent :snap-other) (:shadow :masked) (:export :local)) t)
(let ((seen nil)) (do-symbols (s :snap-child) (pushnew (symbol-name s) seen :test #'equal)) (sort seen #'string<))
(let ((seen nil)) (do-external-symbols (s :snap-child) (push (symbol-name s) seen)) (sort seen #'string<))
(let ((seen nil)) (with-package-iterator (next :snap-child :external :internal :inherited) (loop (multiple-value-bind (more s status pkg) (next) (unless more (return)) (pushnew (list (symbol-name s) status (eq pkg (find-package :snap-child)) (eq s (find-symbol (symbol-name s) pkg))) seen :test #'equal)))) (sort seen #'string< :key #'car))
(let ((pkg (make-package "SNAP-REMOVE" :use nil)) (n 0)) (dotimes (i 90) (intern (write-to-string i) pkg)) (do-symbols (s pkg) (when (unintern s pkg) (incf n))) (list n (do-symbols (s pkg) (return t)) (delete-package pkg)))
(let ((found nil)) (do-external-symbols (s :keyword) (when (eq s :snap-child) (setf found t))) found)
;;; A present import hides its inherited copy. NIL is itself a symbol.
(let ((p (make-package "SNAP-IMPORT" :use '(:snap-parent)))) (import 'snap-parent:shared p) (import (list nil) p) (let ((all nil) (own nil)) (do-symbols (s p) (pushnew (symbol-name s) all :test #'equal)) (loop for s being the present-symbols of p do (push (symbol-name s) own)) (list (sort all #'string<) (sort own #'string<) (delete-package p))))
(let ((p (make-package "SNAP-CL" :use '(:cl)))) (let ((n 0) (exports 0)) (do-symbols (s p) (when (null s) (incf n))) (do-external-symbols (s :cl) (incf exports)) (list n exports (delete-package p))))
;;; Each traversal has a separate cursor. Reusing a snapshot must observe edits.
(defun snap-counts (packages) (let ((i 0) (e 0) (h 0) (n 0)) (with-package-iterator (step-snap packages :internal :external :inherited) (loop (multiple-value-bind (more sym status pkg) (step-snap) (unless more (return)) (unless (and (eq sym (find-symbol (symbol-name sym) pkg)) (eq status (nth-value 1 (find-symbol (symbol-name sym) pkg)))) (error "bad entry")) (when (null sym) (incf n)) (ecase status (:internal (incf i)) (:external (incf e)) (:inherited (incf h)))))) (list i e h n)))
(let ((p (make-package "SNAP-EDIT" :use nil))) (import (list nil) p) (let ((s (intern "ONE" p))) (list (snap-counts p) (snap-counts p) (progn (export s p) (snap-counts p)) (progn (unexport s p) (snap-counts p)) (progn (intern "TWO" p) (snap-counts p)) (progn (unintern s p) (snap-counts p)) (delete-package p))))
(let ((p (make-package "SNAP-PLAIN" :use '(:snap-parent))) (n 0)) (list (snap-counts (list p :snap-parent)) (with-package-iterator (step-snap (progn (incf n) p) :inherited) (loop while (step-snap) count t)) n (delete-package p)))
(let ((p (make-package "SNAP-CURSOR" :use nil))) (dotimes (i 60) (intern (write-to-string i) p)) (snap-counts p) (with-package-iterator (outer p :internal :external) (loop (multiple-value-bind (more sym) (outer) (unless more (return)) (unintern sym p)))) (list (snap-counts p) (delete-package p)))
