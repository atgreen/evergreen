;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; A hit must return both the right symbol and the right status.
(in-package :cl-user)

(defun check-intern-hits (iterations package)
  (let ((names '("ID" "NAME" "SCORE" "TAGS"))
        (symbols '(:id :name :score :tags)))
    (dotimes (i iterations)
      (let ((expected symbols))
        (dolist (name names)
          (multiple-value-bind (symbol status) (intern name package)
            (unless (and (eq symbol (car expected)) (eq status :external))
              (error "Wrong INTERN result for ~S" name)))
          (setf expected (cdr expected)))))))

(let ((package (find-package :keyword)))
  (check-intern-hits 10000 package)
  (dotimes (i 3) (time (check-intern-hits 100000 package)))
  (write-line "INTERN-PASSED"))
