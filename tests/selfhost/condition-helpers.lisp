;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; The native macro expander and the final program both need the library.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun continue-probe ()
    (handler-bind ((error (lambda (c)
                            (when (find-restart 'continue c)
                              (invoke-restart 'continue)))))
      (cerror "Keep ~A" "Probe ~A" 42)
      42)))

(defmacro helper-result ()
  (list 'quote (list (continue-probe) (software-type) (machine-type)
                     (enough-namestring "/tmp/file.lisp" "/tmp/"))))

(defun main ()
  (values (first (helper-result))
          (equal (helper-result) (list (continue-probe) (software-type) (machine-type)
                                       "file.lisp"))))
