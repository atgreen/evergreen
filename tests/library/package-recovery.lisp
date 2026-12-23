;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun package-choices (fn) (let ((before (compute-restarts))) (handler-bind ((package-error (lambda (c) (return-from package-choices (not (null (set-difference (compute-restarts c) before))))))) (funcall fn))))
(progn (make-package "EG-PARENT" :use nil) (make-package "EG-CHILD" :use '("EG-PARENT")) t)
(package-choices (lambda () (make-package "EG-PARENT")))
(package-choices (lambda () (make-package "EG-FRESH" :nicknames '("EG-CHILD"))))
(package-choices (lambda () (delete-package "EG-ABSENT")))
(package-choices (lambda () (delete-package "EG-PARENT")))
(progn (intern "X" "EG-CHILD") (package-choices (lambda () (import (make-symbol "X") "EG-CHILD"))))
(progn (make-package "EG-OTHER" :use nil) (shadow "HIDDEN" "EG-CHILD") (use-package "EG-OTHER" "EG-CHILD") (dolist (p '("EG-PARENT" "EG-OTHER")) (export (intern "HIDDEN" p) p)) (delete-package "EG-CHILD"))
(list (find-package "EG-CHILD") (package-used-by-list "EG-PARENT") (package-used-by-list "EG-OTHER"))
(let ((p (eval '(defpackage "EG-SIZED" (:use) (:size 16) (:export "X"))))) (list (package-name p) (nth-value 1 (find-symbol "X" p))))
(handler-case (eval '(in-package "EG-ABSENT")) (package-error () :missing))
