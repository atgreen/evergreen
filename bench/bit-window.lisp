;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Feed to the REPL to time a shift whose count crosses zero.
(defun bit-window (word offset index)
  (declare (type (signed-byte 33) word)
           (type (integer 0 7) offset) (type (integer 0 4) index))
  (ash word (+ offset (* index -8))))
(defun window-batch ()
  (let ((start (get-internal-real-time)) (s 0))
    (dotimes (i 1000000)
      (incf s (bit-window -12345 (logand i 7) (logand i 3))))
    (list (- (get-internal-real-time) start) s
          (egcl-ext:function-tier 'bit-window))))
(dotimes (i 12000) (bit-window -12345 3 2))
(loop repeat 200 until (= (egcl-ext:function-tier 'bit-window) 2)
      do (dotimes (i 1000) (bit-window -12345 3 2)) (sleep 0.02))
(assert (= (egcl-ext:function-tier 'bit-window) 2))
(list internal-time-units-per-second (window-batch) (window-batch))
(loop repeat 7 collect (window-batch))
