;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Time repeated ordinary variable references in a resident function.
(in-package :cl-user)
(defparameter *resident-count* 3)
(defun sum-current (n)
  (let ((total 0))
    (dotimes (i n total) (incf total *resident-count*))))
(defun check-current (expected)
  (unless (= (sum-current 2000000) expected)
    (error "Wrong dynamic value")))
(check-current 6000000)
(dotimes (i 5)
  (time (check-current 6000000))
  (let ((*resident-count* 7)) (time (check-current 14000000))))
(check-current 6000000)
(write-line "RESIDENT-PASSED")
