;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let ((bytes (emit-baseline 1 1 1 3 '((1 :constant 1 1) (2 :add 2 0 1) (3 :return 2)))))
    (loop for i from 0 below (length bytes) collect (aref bytes i))))
