;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :join-results-test (:use :cl))
(in-package :join-results-test)

(defun joined (fn)
  (multiple-value-list
   (egcl-thread:join-thread (egcl-thread:make-thread fn) :default :failed)))

(assert (equal (joined (lambda () :egcl-thread-unhandled)) '(:egcl-thread-unhandled t)))
(assert (equal (joined (lambda () nil)) '(nil t)))
(assert (equal (joined (lambda () (values))) '(nil t)))
(assert (equal (joined (lambda () (values '(:ok) nil))) '((:ok) t)))
(assert (equal (joined (lambda () (error "failed"))) '(:failed nil)))
(assert (equal (joined (lambda () (egcl-thread:terminate-thread (egcl-thread:current-thread))))
               '(:failed nil)))

;; A timed out join must leave the result available for the next join.
(let ((gate (egcl-thread:make-mutex)) child)
  (egcl-thread:with-mutex (gate)
    (setf child (egcl-thread:make-thread (lambda () (egcl-thread:with-mutex (gate) :ok))))
    (assert (equal (multiple-value-list (egcl-thread:join-thread child :timeout 0))
                   '(nil nil))))
  (assert (equal (multiple-value-list (egcl-thread:join-thread child)) '(:ok t))))
(write-line "join results passed")
