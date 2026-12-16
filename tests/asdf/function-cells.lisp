;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; The precise-time protocol installs defaults through SETF and replaces
;; them in another file. Already compiled callers must observe the change.
(setf (fdefinition 'clock-default) (lambda () 1))
(defun read-clock-default () (clock-default))
(assert (= 1 (read-clock-default)))
(let ((n 2))
  (let ((f (lambda () n)))
    (assert (eq f (setf (fdefinition 'clock-default) f)))
    (assert (eq f (fdefinition 'clock-default)))))
(assert (= 2 (read-clock-default)))
(funcall #'(setf fdefinition) (lambda () 3) 'clock-default)
(assert (= 3 (read-clock-default)))
(setf (symbol-function 'clock-default) (lambda () 4))
(assert (= 4 (read-clock-default)))
(setf (fdefinition 'copy-car) #'car)
(assert (= 42 (copy-car '(42))))
(setf (fdefinition '(setf write-first))
      (lambda (value pair) (setf (car pair) value)))
(let ((pair (list 10)))
  (setf (write-first pair) 11)
  (assert (= 11 (car pair))))
(assert (handler-case (setf (fdefinition 'clock-default) 42) (type-error () t)))
(assert (handler-case (setf (fdefinition '(setf bad bad)) #'car) (type-error () t)))
(assert (= 4 (read-clock-default)))
