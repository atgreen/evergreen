;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun call-hook (hook fn &rest args)
  (apply (or hook 'funcall) fn args))
(defun main ()
  (let ((n 37))
    (values (multiple-value-list (call-hook nil (lambda () (values n 1 2 3 4 5))))
            (call-hook #'funcall (lambda (x) (+ x n)) 5)
            (apply 'funcall '+ '(1 2 3 4 5 6 7 8 9))
            (multiple-value-list (funcall (fdefinition 'funcall) #'values))
            (mapcar #'funcall (list (lambda () n) (lambda () (+ n 1)))))))
