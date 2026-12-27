;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A finished carrier returns its allocation buffer while the main
;;; thread, by then the only one left, allocates and collects. The buffer
;;; must not come back after such a collection.
(defpackage :carrier-exit-test (:use :cl))
(in-package :carrier-exit-test)

(defun work (n)
  (egcl-fiber:make-fiber
   (lambda ()
     (let ((list (loop for k below 40 collect (list n k))))
       (egcl-fiber:fiber-yield)
       (reduce #'+ list :key #'second)))))

(defun churn (n)
  (let ((kept nil))
    (dotimes (i n (length kept))
      (push (list i (vector i)) kept)
      (when (> (length kept) 20) (setf kept nil)))))

(let ((bad 0))
  (dotimes (i 300)
    (let ((fibers (loop for n below 6 collect (work n))))
      (egcl-fiber:run-fibers fibers :carrier-count 4)
      (egcl-ext:gc)
      (churn 40)
      (egcl-ext:gc)
      (unless (equal (mapcar #'egcl-fiber:fiber-join fibers) '(780 780 780 780 780 780)) (incf bad))))
  (format t "~D~%" bad))
