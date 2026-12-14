;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defstruct (icon (:include pixel)) name)

(defun collect-structure ()
  (let ((p (make-icon :name :special)))
    ;; Two subsequent allocations poll and promote P before the store.
    (make-empty)
    (make-empty)
    (setf (point-y p) (list 42))
    (make-empty)
    (let ((copy (copy-point p)))
      (setf (point-y p) nil)
      (values (point-type copy) (icon-name copy) (point-y copy) (point-y p)))))
