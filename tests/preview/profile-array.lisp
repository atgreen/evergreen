;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (n)
  (let ((bytes (make-array 4 :element-type '(unsigned-byte 8) :initial-element 255))
        (sum 0))
    (dotimes (i n sum)
      (setf sum (+ sum (aref bytes (logand i 3)))))))
