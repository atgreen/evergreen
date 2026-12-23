;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :loop-parent (:use) (:export :a :ab :masked :λ))
(defpackage :loop-owner (:use :loop-parent) (:shadow :masked) (:export :b :aa))
(defpackage :loop-user (:use :loop-owner))
(in-package :cl-user)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun visit-symbols ()
    (let ((calls 0) (names nil) (outside nil) (shadow nil))
      (multiple-value-bind (end count)
          (do-symbols (s (progn (setf calls (+ calls 1)) :loop-owner)
                         (values s calls))
            (when (eq s (find-symbol "MASKED" :loop-owner)) (setf shadow t))
            (push (symbol-name s) names))
        (do-external-symbols (s :loop-owner)
          (push (symbol-name s) outside))
        ;; Host and target package tables can visit symbols in different
        ;; orders. Retain every name so duplicates and omissions still fail.
        (list end count (sort names #'string<) (sort outside #'string<) shadow
              (do-symbols (s :loop-parent) (when (eq s 'loop-parent:a) (return :found))))))))

(defmacro host-visit () (list 'quote (visit-symbols)))

(defun main ()
  (let ((parent (find-package :loop-parent)))
    (values (host-visit) (visit-symbols)
            (handler-case (delete-package parent)
              (package-error (c) (eq parent (package-error-package c))))
            (eq parent (find-package :loop-parent))
            (let ((*package* (find-package :loop-owner)) (count 0))
              (do-external-symbols (s)
                (unintern s)
                (setf count (+ count 1)))
              count)
            (find-symbol "AA" :loop-user)
            (unuse-package :loop-owner :loop-user)
            (delete-package :loop-owner)
            (package-used-by-list parent))))

(defpackage :lots (:use))
(in-package :cl-user)
(defun remove-current ()
  (let ((n 0) (pkg (find-package :lots)))
    (dotimes (i 90)
      (intern (format nil "KEY-~D" i) pkg))
    (do-symbols (s pkg)
      (unless (unintern s pkg) (error "duplicate"))
      (setf n (+ n 1)))
    (values n (do-symbols (s pkg) (return s)) (delete-package pkg))))
