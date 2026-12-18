;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; LOAD :VERBOSE prints a comment line and :PRINT prints each top-level
;;; form's values (GitHub #670, ANSI LOAD.5-LOAD.10).
(flet ((output (&rest keys)
         (with-output-to-string (*standard-output*)
           (with-input-from-string (s "(defun lp-f () 'good) (+ 1 2) (values)")
             (apply #'load s keys)))))
  (let ((verbose (output :verbose t)) (print (output :print t)) (quiet (output)))
    (list (not (null (position #\; verbose)))
          (not (null (search "3" print)))
          (not (null (search "LP-F" print)))
          (string= quiet "")
          (lp-f))))
