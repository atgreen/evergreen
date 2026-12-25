;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :fiber-scheduler-tests (:use :cl :egcl-fiber))
(in-package :fiber-scheduler-tests)

;; A carrier with no work must wake for a late submission, a timer and
;; shutdown. A cancelled long timer must not keep the group alive.
(let* ((group (start-fibers nil :carrier-count 2))
       (sleeper (make-fiber (lambda ()
                              (handler-case (fiber-sleep 30)
                                (fiber-cancelled () :cancelled))))))
  (sleep 0.01)
  (submit-fiber group sleeper)
  (assert (loop repeat 1000 thereis (eq (fiber-state sleeper) :suspended)
                do (sleep 0.001)))
  (submit-fiber group (make-fiber (lambda () (sleep 0.002) :short)))
  (submit-fiber group (make-fiber (lambda ()
                                    (fiber-sleep 0.002)
                                    (cancel-fiber sleeper)
                                    :awake)))
  (format t "timers ~S~%" (finish-fibers group)))

;; Move the descriptors and both mutex words while their wait queues
;; are populated. Hold each lock over a yield to force same-carrier waits.
(dolist (carriers '(1 4))
  (let* ((a (egcl-thread:make-mutex)) (b (egcl-thread:make-mutex))
         (counts (vector 0 0))
         (fibers
           (loop for i below 32 collect
             (let* ((index (mod i 2)) (lock (if (zerop index) a b)))
               (make-fiber (lambda ()
                             (dotimes (j 8)
                               (egcl-thread:with-mutex (lock)
                                 (let ((old (svref counts index)))
                                   (fiber-yield)
                                   (setf (svref counts index) (1+ old)))))
                             index)))))
         group)
    (egcl-thread:with-mutex (a)
      (egcl-thread:with-mutex (b)
        (setf group (start-fibers fibers :carrier-count carriers))
        (assert (loop repeat 1000
                      thereis (every (lambda (f) (eq (fiber-state f) :suspended)) fibers)
                      do (sleep 0.001)))
        (egcl-ext:gc :full t)
        (assert (equal fibers (list-all-fibers)))))
    (assert (= 1 (fiber-join (second fibers))))
    (assert (not (member (second fibers) (list-all-fibers))))
    (assert (equal (finish-fibers group) (mapcar #'fiber-join fibers)))
    (format t "locks ~D ~S ~S~%" carriers counts (list-all-fibers))))

;; Timing out must unlink the waiter before another wait on the same word.
(let ((lock (egcl-thread:make-mutex)) group)
  (egcl-thread:with-mutex (lock)
    (setf group (start-fibers
                 (list (make-fiber (lambda () (egcl-thread:grab-mutex lock :timeout 0.005)))
                       (make-fiber (lambda () (egcl-thread:with-mutex (lock) :ok))))
                 :carrier-count 1))
    (assert (null (fiber-join (first (list-all-fibers))))))
  (format t "timeout ~S~%" (finish-fibers group)))

;; Idle hooks still run, including after the last stack has retired.
(let* ((ran nil)
       (group (start-fibers nil :carrier-count 1
                           :idle-hook (lambda (g) (declare (ignore g)) (setf ran t)))))
  (assert (loop repeat 1000 thereis ran do (sleep 0.001)))
  (submit-fiber group (make-fiber (lambda () (setf ran nil) 42)))
  (assert (loop repeat 1000 thereis (and (fiber-group-done-p group) ran) do (sleep 0.001)))
  (assert (equal '(42) (finish-fibers group))))

(dotimes (i 10)
  (assert (null (run-fibers nil :carrier-count 2))))
(write-line "shutdown")
