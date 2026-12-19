;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; ironclad defines MAKE-LOAD-FORM methods inside
;;; (eval-when (:compile-toplevel ...)). That compile-time DEFMETHOD must
;;; add to the live generic: it used to make a separate one that hid the
;;; real MAKE-LOAD-FORM from every later DEFMETHOD, so a later file's
;;; macro could not put its structure in a FASL (lisp-namespace, eg2-pjom).
;;; tests/ports/run.sh expects COMPILE-TIME-METHODS-PASS.
(defpackage :compile-time-methods-test (:use :cl))
(in-package :compile-time-methods-test)

(defun compile-and-load (name text)
  (let ((source (format nil "target/compile-time-methods-~A.lisp" name))
        (fasl (merge-pathnames (format nil "target/compile-time-methods-~A.fasl" name))))
    (with-open-file (out source :direction :output :if-exists :supersede)
      (write-string text out))
    (unwind-protect (load (compile-file source :output-file fasl))
      (delete-file source)
      (when (probe-file fasl) (delete-file fasl)))))

(defun run ()
  (compile-and-load "early" "(defpackage :ctm-early (:use :cl))
(in-package :ctm-early)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass point () ((x :initarg :x)))
  (defmethod make-load-form ((p point) &optional env)
    (declare (ignore env))
    (make-load-form-saving-slots p)))
")
  (compile-and-load "macro" "(defpackage :ctm-probe (:use :cl))
(in-package :ctm-probe)
(defstruct (ns (:constructor ns (name))) name)
(defmethod make-load-form ((n ns) &optional env)
  (make-load-form-saving-slots n :environment env))
(defvar *table* (make-hash-table))
(defmacro def-ns (name)
  `(setf (gethash ',name *table*) ,(ns name)))
")
  (compile-and-load "use" "(in-package :ctm-probe)
(def-ns foo)
")
  (let ((ns (gethash (find-symbol "FOO" "CTM-PROBE")
                     (symbol-value (find-symbol "*TABLE*" "CTM-PROBE")))))
    (and ns (eq (funcall (find-symbol "NS-NAME" "CTM-PROBE") ns)
                (find-symbol "FOO" "CTM-PROBE")))))

(format t "~&COMPILE-TIME-METHODS-~:[FAIL~;PASS~]~%"
        (handler-case (run)
          (error (c) (format t "~&~A~%" c) nil)))
