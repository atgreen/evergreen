;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :bench-app)

(defun run ()
  (dotimes (i 96)
    (let ((count 0) (characters 0))
      (do-external-symbols (symbol :cl)
        (incf count)
        (incf characters (length (symbol-name symbol))))
      (unless (and (= 978 count) (= 11271 characters))
        (error "Unexpected COMMON-LISP exports")))))
