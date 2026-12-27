;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Feed this file to the REPL so that the functions use the resident
;; compiler. Each batch returns (checksum elapsed-ticks tier).
(defparameter *octets* (make-array 4097 :element-type '(unsigned-byte 8)
                                        :initial-element 255))
(defun sum-fix (a n start)
  (let ((s start))
    (declare (type fixnum s))
    (dotimes (i n s) (incf s (aref a i)))))
(defun batch ()
  (let ((start (get-internal-real-time)))
    (let ((total (loop repeat 1024 sum (sum-fix *octets* 4097 -77))))
      (list total (- (get-internal-real-time) start)
            (egcl-ext:function-tier 'sum-fix)))))
(list internal-time-units-per-second (batch) (batch))
(loop repeat 7 collect (batch))
