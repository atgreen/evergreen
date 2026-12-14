;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defmacro setter-text ()
  (format nil "*~A-~A-~A-~A*" :deprecated-function :style-warning
          '(setf component-property) :notified-p))

(defun main ()
  (let ((tail (list :one "two" nil))
        (control (copy-seq "~A / ~S")))
    (values (setter-text)
            (format nil "~A" '(setf component-property))
            (format nil "~S" '(:one ("a" . 2) nil))
            (format nil control (list tail tail) (cons tail tail))
            (format nil "~{~A~^, ~}" '((1 2) (3 . 4))))))
