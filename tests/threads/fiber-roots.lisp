;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Suspend each fiber with live heap objects, then move the objects
;;; while other stacks are parked. Exercise both single and multiple carriers.
(defpackage :fiber-roots-test (:use :cl))
(in-package :fiber-roots-test)

(defvar *current* nil)
(defun reader (n)
  (egcl-fiber:make-fiber
   (lambda ()
     (let* ((*current* (list n)) (saved (vector *current*)))
       (dotimes (i 32)
         (egcl-fiber:fiber-yield)
         (when (and (zerop n) (zerop (mod i 8))) (egcl-ext:gc :full t))
         (assert (eq *current* (svref saved 0))))
       (car *current*)))))

(dolist (carriers '(1 2))
  (let ((fibers (loop for n below 8 collect (reader n))))
    (egcl-fiber:run-fibers fibers :carrier-count carriers)
    (format t "~D ~S~%" carriers (mapcar #'egcl-fiber:fiber-join fibers))))
