;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :cl-user)
(defun read-quantity (text)
  (handler-case (parse-integer text)
    (parse-error () 0)
    (error () -1)))
(defun check-quantities (n)
  (let ((fields #("14" "27" "83" "136" "29" "6" "91" "58" "10" "not-recorded"))
        (total 0))
    (dotimes (i n)
      (incf total (read-quantity (aref fields (mod i 10)))))
    (unless (= total (* 454 (truncate n 10))) (error "Bad sum ~S" total))
    total))
