;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun update-keys ()
    (let* ((keys (list :version 1)) (alias keys))
      (list (setf (getf keys :version) 2)
            (getf alias :version)
            (setf (getf keys :extra) 3)
            (getf keys :extra)
            (getf keys :version)))))
(defmacro during-expansion () (list 'quote (update-keys)))
(defun main () (values (during-expansion) (update-keys)))
