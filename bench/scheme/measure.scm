;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;; One run of the input is a unit of work. Validate both calibration and
;; measurement with the original benchmark's own result predicate.
(define (run-r7rs-benchmark name count thunk correct?)
  (define (batch units)
    (let ((start (current-jiffy)))
      (let loop ((n (* units count)) (result #f))
        (if (> n 0)
            (loop (- n 1) (thunk))
            (let ((ticks (- (current-jiffy) start)))
              (if (correct? result)
                  ticks
                  (error "incorrect result" name result)))))))
  (let ((hz (jiffies-per-second)))
    (let calibrate ((units 1))
      (let ((ticks (batch units)))
        (cond ((>= (* ticks 20) hz)
               (let ((elapsed (batch units)))
                 (display "verified ")
                 (write units) (display " ")
                 (write elapsed) (display " ")
                 (write hz) (newline)))
              ((>= units 1048576) (error "timer did not advance"))
              (else (calibrate (* 2 units))))))))
