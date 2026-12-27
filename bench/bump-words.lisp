;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Run on the resident compiler with the REPL on stdin.
(defparameter *words* (make-array 8 :element-type '(unsigned-byte 16)
                                    :initial-element 65535))
(defun bump-words (a n)
  (dotimes (i n a)
    (let ((j (logand 7 i)))
      (setf (aref a j) (logand 65535 (1+ (aref a j)))))))
(defun bump-batch ()
  (let ((start (get-internal-real-time)))
    (dotimes (i 10000) (bump-words *words* 128))
    (list (- (get-internal-real-time) start) (aref *words* 0)
          (egcl-ext:function-tier 'bump-words))))
(dotimes (i 12000) (bump-words *words* 8))
(sleep 0.2)
(dotimes (i 12000) (bump-words *words* 8))
(sleep 0.2)
(list internal-time-units-per-second (egcl-ext:function-tier 'bump-words))
(list (bump-batch) (bump-batch))
(loop repeat 7 collect (bump-batch))
