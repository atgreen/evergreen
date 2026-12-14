;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun stability ()
    (let* ((rows '((2 a) (1 b) (2 c) (1 d) (2 e)))
           (v (make-array 6 :initial-contents (append rows '((9 tail))) :fill-pointer 5))
           (sorted (stable-sort v #'> :key (lambda (item) (car item)))))
      (list (apply 'stable-sort (copy-list rows) #'< '(:key car))
            (eq v sorted) (coerce sorted 'list) (aref v 5)
            (stable-sort nil #'<)))))
(defmacro compiled-sort () (list 'quote (stability)))
(defun main () (values (compiled-sort) (stability)))
