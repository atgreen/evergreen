;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun scan-probe (items direction)
    ;; Like UIOP's FIND-PREFERRED-FILE, choose a function at run time.
    (let ((pred (ecase direction (:output 'identity) (:input 'not))))
      (list (find-if pred items :start 1)
            (find-if pred items :from-end t)
            (count-if pred items)
            (position-if pred items :end 3)
            (count 42 items :start 1)
            (position 42 items :start 1)))))
(defmacro scanned ()
  (list 'quote (scan-probe '(nil 42 nil 43) :output)))
(defun main ()
  (values (scanned) (scan-probe '(nil 42 nil 43) :input)))
