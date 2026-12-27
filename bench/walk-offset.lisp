;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Feed to the REPL for a mutable closure in a promoted loop.
(defun make-offset (x) (values (lambda (i) (+ i x)) (lambda (y) (setq x y))))
(defun walk-offset (fn n)
  (let ((s 0)) (dotimes (i n s) (incf s (funcall fn i)))))
(defparameter *offset* (make-offset 7))
(defun walk-batch ()
  (let ((start (get-internal-real-time)) (s 0))
    (dotimes (i 125000) (incf s (walk-offset *offset* 8)))
    (list (- (get-internal-real-time) start) s
          (egcl-ext:function-tier 'walk-offset))))
(dotimes (i 12000) (walk-offset *offset* 8))
(loop repeat 200 until (= (egcl-ext:function-tier 'walk-offset) 2)
      do (dotimes (i 1000) (walk-offset *offset* 8)) (sleep 0.02))
(assert (= (egcl-ext:function-tier 'walk-offset) 2))
(list internal-time-units-per-second (walk-batch) (walk-batch))
(loop repeat 7 collect (walk-batch))
