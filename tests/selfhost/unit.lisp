;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun current-unit () (symbol-value 'egcl::*compilation-unit*))
  (defun unit-probe ()
    (let ((n 0))
      (list
       (multiple-value-list
        (with-compilation-unit ()
          (let ((outer (current-unit)))
            (values
             (with-compilation-unit (:override (progn (incf n) nil))
               (eq outer (current-unit)))
             (catch 'done
               (with-compilation-unit (:override (incf n))
                 (throw 'done (eq outer (current-unit)))))
             (eq outer (current-unit))))))
       n (boundp 'egcl::*compilation-unit*)))))
(defmacro captured () (list 'quote (unit-probe)))
(defun main () (values (captured) (unit-probe)))
