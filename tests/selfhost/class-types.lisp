;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defclass base () ())
  (defclass child (base) ())
  (defun probe ()
    (let ((base (find-class 'base)) (child (find-class 'child)))
      (list (multiple-value-list (subtypep child 'base))
            (multiple-value-list (subtypep 'child base))
            (multiple-value-list (subtypep child 'child))
            (multiple-value-list (subtypep 'child 'base))
            (multiple-value-list (subtypep base child))
            (multiple-value-list (subtypep 'base child))
            (multiple-value-list (subtypep (find-class 'integer) 'number))
            (multiple-value-list (subtypep 'character (find-class t)))))))
(defmacro compiled-types () (list 'quote (probe)))
(defun main () (values (compiled-types) (probe)))
