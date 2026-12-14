;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun accumulate (fn key value result) (funcall fn key value result))
  (defun list-operations ()
    (let* ((pairs (accumulate #'acons :a 1 (pairlis '(:b) '(2))))
           (copied (copy-tree pairs))
           (items (make-list 3 :initial-element 7))
           (seen nil))
      (mapc (lambda (x) (push x seen)) '(1 2 3))
      (list (cdr (assoc :a pairs)) (cdr (assoc :b copied))
            (eq (car pairs) (car copied))
            (list-length items) (ldiff items (cdr items))
            (member-if (lambda (x) (= x 2)) '(1 2 3))
            (map-into items '1+ '(1 2 3))
            (nreconc seen '(4))))))
(defmacro during-expansion () (list 'quote (list-operations)))
(defun main () (values (during-expansion) (list-operations)))
