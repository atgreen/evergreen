;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; DEFSTRUCT's :PRINT-FUNCTION (object stream depth) and :PRINT-OBJECT
;;; (object stream) options, as a lambda or a function name, inherited by
;;; :INCLUDE, and bare for the default printer. serapeum's DEFCONSTRUCTOR
;;; expands to :PRINT-FUNCTION.
(defstruct (sp-a (:print-function (lambda (o s d) (declare (ignore d)) (format s "#<SP-A ~A>" (sp-a-x o))))) x)
(defun print-sp-b (o s d) (format s "#<SP-B ~A ~A>" (sp-b-x o) d))
(defstruct (sp-b (:print-function print-sp-b)) x)
(defstruct (sp-c (:print-object (lambda (o s) (format s "#<SP-C ~A>" (sp-c-x o))))) x)
(defstruct (sp-d (:include sp-a)) y)
(progn (defstruct (sp-e (:print-function))) (defstruct (sp-f (:print-object) (:conc-name sp-f/)) x) nil)
(list (prin1-to-string (make-sp-a :x 1)) (prin1-to-string (make-sp-b :x 2)) (princ-to-string (make-sp-c :x 3)) (format nil "~A" (list (make-sp-d :x 4))))
(list (sp-e-p (make-sp-e)) (sp-f/x (make-sp-f :x 5)))
