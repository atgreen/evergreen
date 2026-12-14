;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun trim-examples ()
    (list (string-trim "*" '*value*)
          (string-left-trim '(#\Space #\-) " -a-b- ")
          (string-right-trim #(#\*) :*name*)
          (string-trim "λ" "λλ中λ")
          (string-trim "ab" "abba")
          (string-trim "" #\x)
          (string-trim "x" ""))))
(defmacro during-expansion () (list 'quote (trim-examples)))
(defun main () (values (during-expansion) (trim-examples)))
