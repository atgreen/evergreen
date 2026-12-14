;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defclass session ()
  ((history :accessor history-of :initform nil)
   (counted :initform 0)))
(defun main ()
  (let ((obj (make-instance 'session)) (calls 0))
    (with-accessors ((history history-of)) (progn (incf calls) obj)
      (push 1 history)
      (push 2 history)
      (with-slots ((alias history) counted) (progn (incf calls) obj)
        (setf counted (pop alias))
        (values calls (let ((history 99)) history) history counted
                (slot-value obj 'counted) (history-of obj))))))
