;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Keep a boxed result live through adoption and full collection. Exercise
;; exact and inexact division, comparison and nonfinite slow paths too.
(defun arithmetic-worker (offset)
  (let ((sum 0d0))
    (dotimes (i 25000)
      (let ((n (+ i offset)))
        (unless (and (= (numerator n) n) (= (denominator n) 1)
                     (= (/ (* 3 n) 3) n) (< n (1+ n))
                     (or (not (zerop (mod i 1000)))
                         (= (/ (1+ (* 2 n)) 2) (+ n 1/2))))
          (return-from arithmetic-worker :wrong))
        (incf sum (+ n 0.5d0)))
      (when (and (zerop offset) (zerop (mod i 5000)))
        (egcl-ext:gc :full t)))
    (and (= sum (+ 312500000 (* 25000 offset)))
         (handler-case (progn (* sum 1d308) nil)
           (floating-point-overflow () t)))))
(let ((threads (loop for i below 4
                     collect (let ((k i))
                               (egcl-thread:make-thread
                                (lambda () (arithmetic-worker k)))))))
  (format t "~S~%" (mapcar #'egcl-thread:join-thread threads)))
