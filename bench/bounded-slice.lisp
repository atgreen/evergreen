;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Run on the resident compiler with the REPL on stdin.
(defparameter *slice* (make-array 80 :element-type '(unsigned-byte 8)
                                      :initial-element 3))
(defun bounded-slice (v start n)
  (declare (type (integer 0 63) start n))
  (let ((j start) (s 0))
    (declare (type (integer 0 63) j))
    (dotimes (i n s) (incf s (aref v j)) (incf j))))
(defun slice-batch ()
  (let* ((start (get-internal-real-time))
         (sum (loop repeat 50000 sum (bounded-slice *slice* 1 62))))
    (list (- (get-internal-real-time) start) sum (egcl-ext:function-tier 'bounded-slice))))
(dotimes (i 12000) (bounded-slice *slice* 1 8))
(sleep 0.2)
(list internal-time-units-per-second (egcl-ext:function-tier 'bounded-slice))
(list (slice-batch) (slice-batch))
(loop repeat 7 collect (slice-batch))
