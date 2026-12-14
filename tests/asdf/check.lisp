;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)

(defun main ()
  (assert (string= "3.3.7" (asdf:asdf-version)))
  (assert (member :asdf3.3 *features*))
  (assert (eq (find-package :cl) (uiop:find-package* :common-lisp)))
  (assert (null (uiop:find-package* :egcl-asdf-absent nil)))
  (format t "EGCL-ASDF-LOADED ~A ~A~%" (lisp-implementation-type) (asdf:asdf-version))
  (asdf:load-asd (truename "egcl-asdf-probe.asd"))
  (let ((system (asdf:registered-system "egcl-asdf-probe")))
    (assert (typep system 'asdf:system))
    (assert (equal '("package" "consumer")
                   (mapcar #'asdf:component-name (asdf:component-children system)))))
  (format t "EGCL-ASDF-REGISTERED ~A ~A~%" (lisp-implementation-type) (asdf:asdf-version))
  (asdf:load-system "egcl-asdf-probe")
  (assert (= 42 (uiop:symbol-call :egcl-asdf-probe :answer)))
  (format t "~&EGCL-ASDF-PASS ~A ~A~%" (lisp-implementation-type) (asdf:asdf-version))
  (values))
