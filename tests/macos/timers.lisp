;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; macOS coalesces condition-variable and nanosleep timers, so on a
;;; GitHub runner a 10 ms sleep took 20 to 45 ms (eg2-vfq3.6). Twenty
;;; 10 ms sleeps, by a fiber on its carrier and by a thread, must each
;;; finish within 0.4 s. Prints the times and exits nonzero otherwise.
(defun seconds (thunk)
  (let ((start (get-internal-real-time)))
    (funcall thunk)
    (/ (- (get-internal-real-time) start) internal-time-units-per-second 1.0d0)))

(let* ((fiber (seconds (lambda ()
                         (egcl-fiber:run-fibers
                          (list (egcl-fiber:make-fiber
                                 (lambda () (dotimes (i 20) (egcl-fiber:fiber-sleep 0.01)))))
                          :carrier-count 1))))
       (thread (seconds (lambda () (dotimes (i 20) (sleep 0.01)))))
       (ok (and (< fiber 0.4) (< thread 0.4))))
  (format t "20 x 10 ms: fiber ~,3F s, thread ~,3F s: ~:[FAIL~;ok~]~%" fiber thread ok)
  (finish-output)
  (egcl-ext:exit :code (if ok 0 1)))
