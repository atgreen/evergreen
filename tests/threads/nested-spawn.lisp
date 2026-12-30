;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :nested-spawn-test (:use :cl))
(in-package :nested-spawn-test)

(defvar *binding* :global)

;; Joining the parent before opening the gate makes the child use its
;; bindings, the shared property list and the collector after parent exit.
(defun check-child (n)
  (let ((gate (egcl-thread:make-mutex)) child)
    (egcl-thread:with-mutex (gate)
      (setf child
            (egcl-thread:join-thread
             (egcl-thread:make-thread
              (lambda ()
                (let ((*binding* :parent))
                  (setf (get 'anchor 'payload) (list n))
                  (egcl-thread:make-thread
                   (lambda ()
                     (egcl-thread:with-mutex (gate)
                       (let ((initial *binding*) (*binding* (list :child n)))
                         (egcl-ext:gc :full t)
                         (list initial *binding* (get 'anchor 'payload))))))))))))
    (assert (equal (egcl-thread:join-thread child)
                   (list :global (list :child n) (list n))))
    (assert (eq *binding* :global))))

(dotimes (i 12) (check-child i))
(write-line "nested spawn passed")
