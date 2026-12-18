;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A loaded form that sets *PACKAGE* chooses the package the next form is
;;; read in, and LOAD restores *PACKAGE* (GitHub #670, ANSI LOAD.15A).
(progn (defpackage :lp-test (:use :cl)) t)
(let ((before (package-name *package*)))
  (with-input-from-string
      (s "(eval-when (:load-toplevel :execute) (setq *package* (find-package \"LP-TEST\")))
          (defun lp-f () 'good)")
    (load s))
  (list (and (find-symbol "LP-F" "LP-TEST") (fboundp (find-symbol "LP-F" "LP-TEST")) t)
        (symbol-name (funcall (find-symbol "LP-F" "LP-TEST")))
        (equal before (package-name *package*))))
