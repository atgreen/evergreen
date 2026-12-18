;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(defgeneric table-cell (transform value &key scale))
(defmethod table-cell ((transform t) value &key scale) (* scale value))
(defmethod table-cell ((transform function) value &key scale)
  (* scale (funcall transform value)))
(defun table-sum (n)
  (let ((sum 0))
    (dotimes (i n) (incf sum (table-cell (if (oddp i) #'1- #'1+) i :scale 2)))
    (unless (= sum (* n (1- n))) (error "sum"))
    sum))
(table-sum 1000)
(time (table-sum 200000))
