;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun walk-list ()
    (let ((seen nil) (n 0) (x (list 1 2 3)))
      (multiple-value-bind (first second)
          (loop for x in (progn (setf n (+ n 1)) x) do
            (push x seen)
            (when (eq x 2) (return (values x n))))
        (list first second seen
              (loop :as tail :on x :doing
                (when (eq (car tail) 3) (return tail)))
              (loop for item in nil do (return item)))))))

(defmacro host-walk () (list 'quote (walk-list)))
(defun main () (values (host-walk) (walk-list)))
