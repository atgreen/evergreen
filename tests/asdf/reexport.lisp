;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defun main ()
  (values (eq (find-package :uiop/cl) (find-package :uiop/common-lisp))
          (eq 'uiop/cl:car 'car)
          (eq 'uiop/package*:define-package 'uiop/package:define-package)
          (nth-value 1 (find-symbol "DEFINE-PACKAGE" :uiop/package*))
          (nth-value 1 (find-symbol "CAR" :uiop/cl))))
