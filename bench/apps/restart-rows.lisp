;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defun bounded-field (v)
  (restart-case
      (if (and (integerp v) (<= 0 v 99)) v
          (error 'type-error :datum v :expected-type '(integer 0 99)))
    (use-default () 0)
    (substitute-field (n) n)))
(defun validate-rows (count)
  (handler-bind ((type-error (lambda (c)
                               (if (minusp (type-error-datum c))
                                   (invoke-restart 'use-default)
                                   (invoke-restart 'substitute-field 99)))))
    (let ((sum 0))
      (dotimes (i count)
        (incf sum (bounded-field (- (mod i 110) 5))))
      (unless (= sum (* 5445 (truncate count 110))) (error "Wrong total"))
      sum)))
