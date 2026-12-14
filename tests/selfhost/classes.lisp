;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
 (defun probe ()
   (let ((int (find-class 'integer)) (std (find-class 'standard-class)))
     (list (class-name int) (eq int (class-of 42)) (eq int (find-class 'integer))
           (typep int 'built-in-class) (typep int 'class)
           (eq (class-of std) std) (typep std 'standard-class) (typep std 'built-in-class)
           (subtypep int (find-class 'number))
           (subtypep (find-class 'number) int)
           (find-class :absent nil)))))
(defmacro m () (list 'quote (probe)))
(defun main () (values (m) (probe) (eq (class-of 42) (find-class 'integer))
                       (eq (class-of (find-class 'standard-class)) (find-class 'standard-class))))
