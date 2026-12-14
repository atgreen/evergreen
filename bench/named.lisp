;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:cl-user)

(declaim (notinline eg2-step)
         (ftype (function (fixnum) (values fixnum &optional)) eg2-step))

(defun eg2-step (x)
  (declare (type fixnum x) (optimize (speed 3) (safety 1)))
  (logand #xffffff (1+ x)))

(defun eg2-chain (n seed)
  (declare (type fixnum n seed) (optimize (speed 3) (safety 1)))
  (let ((x seed))
    (declare (type fixnum x))
    (dotimes (i n x) (setf x (eg2-step x)))))

(defun eg2-sample (n seed)
  (let* ((start (get-internal-run-time))
         (answer (eg2-chain n seed))
         (ticks (- (get-internal-run-time) start)))
    (assert (= answer (logand #xffffff (+ n seed))))
    (format t "~D calls, checksum ~D, ~D ticks at ~D Hz, ~,3F CPU ns/iteration~%"
            n answer ticks internal-time-units-per-second
            (/ (* ticks 1d9) internal-time-units-per-second n))))

(eg2-sample 1000000 17)
(eg2-sample 50000000 17)
