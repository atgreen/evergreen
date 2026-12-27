;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Run on the resident compiler with the REPL on stdin.
(defparameter *scan* (make-array 1024 :element-type '(unsigned-byte 8)
                                      :initial-element 0))
(defun scan-bytes (v y stop x)
  (declare (type (integer 0 1023) x y stop))
  (let ((n 0))
    (loop (when (or (/= (aref v x) (aref v y)) (= n 53) (= x stop)) (return n))
          (setf x (logand (1+ x) 1023) y (logand (1+ y) 1023)
                n (logand 63 (1+ n))))))
(defun scan-batch ()
  (let* ((start (get-internal-real-time))
         (sum (loop repeat 50000 sum (scan-bytes *scan* 3 100 2))))
    (list (- (get-internal-real-time) start) sum (egcl-ext:function-tier 'scan-bytes))))
(loop repeat 12000 sum (scan-bytes *scan* 3 100 2))
(sleep 0.2)
(list internal-time-units-per-second (egcl-ext:function-tier 'scan-bytes))
(list (scan-batch) (scan-batch))
(loop repeat 7 collect (scan-batch))
