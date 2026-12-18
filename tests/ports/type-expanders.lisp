;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; CL::*TYPE-EXPANDERS*, the old Evergreen's DEFTYPE registry, which
;;; ports read (introspect-environment's TYPEXPAND). Rows are
;;; (NAME EXPANDER), newest first; the expander takes the specifier's
;;; arguments. tests/ports/run.sh expects TYPE-EXPANDERS-PASS.

(defpackage :type-expanders-test (:use :cl))
(in-package :type-expanders-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form (error (e) (list :error (princ-to-string e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

;; As the introspect-environment port expands one step.
(defun typexpand-1 (type)
  (let* ((name (if (consp type) (car type) type))
         (entry (and (symbolp name) (assoc name cl::*type-expanders*))))
    (if entry
        (values (apply (second entry) (if (consp type) (cdr type) nil)) t)
        (values type nil))))

(check "internal to CL" (nth-value 1 (find-symbol "*TYPE-EXPANDERS*" "CL")) :internal)
(check "no new CL symbols" (handler-case (progn (read-from-string "cl::no-such-symbol") :read)
                             (error () :refused))
       :refused)
(deftype small (&optional (upper 9)) `(integer 2 ,upper))
(deftype small-alias () 'small)
(check "arguments" (multiple-value-list (typexpand-1 '(small 7))) '((integer 2 7) t))
(check "defaults" (multiple-value-list (typexpand-1 'small)) '((integer 2 9) t))
(check "one step" (multiple-value-list (typexpand-1 'small-alias)) '(small t))
(check "not derived" (multiple-value-list (typexpand-1 'fixnum)) '(fixnum nil))
(deftype small (&optional (upper 5)) `(integer 2 ,upper))
(check "redefined" (typexpand-1 'small) '(integer 2 5))
(check "newest first, once each"
       (let ((names (mapcar #'car cl::*type-expanders*)))
         (list (position 'small names) (count 'small names) (< (position 'small names) (position 'small-alias names))))
       '(0 1 t))
(check "typep" (list (typep 4 'small-alias) (typep 7 'small-alias)) '(t nil))
(format t (if (zerop *failures*) "TYPE-EXPANDERS-PASS~%" "TYPE-EXPANDERS-FAIL ~D~%") *failures*)
