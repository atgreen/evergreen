;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun frob-test ()
    (let ((s "abcabc"))
      (list (uiop/cl::frob-substrings s '("bc") "*")
            (uiop/cl::frob-substrings s '("bc" "a"))
            (eq s (uiop/cl::frob-substrings s '("xyz")))
            (uiop/cl::frob-substrings
              s '("ab") (lambda (part emit) (funcall emit "!") (funcall emit part)))))))
(defmacro host-frob () (list 'quote (frob-test)))
(defun main () (values (host-frob) (frob-test)))
