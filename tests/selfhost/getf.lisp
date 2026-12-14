;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let* ((box (list nil)) (order nil)
         (entry (list :name 'a :index 1 :index 9))
         (result (setf (getf (car (progn (push 1 order) box))
                            (progn (push 2 order) :slot)
                            (progn (push 3 order) 0))
                       (progn (push 4 order) (setf (car box) (list :other 5)) 7))))
    (setf (getf entry :index) 3 (getf entry :name) nil)
    (values result order (getf (car box) :other) (incf (getf (car box) :slot))
            (getf entry :index) (getf entry :name 42)
            (getf entry :missing 42) (getf (cddr (cddr entry)) :index)
            (funcall #'getf entry :index))))
