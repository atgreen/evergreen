;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Diagnostic for tests/sockets/fibers.py on macOS: heartbeat ticks for
;;; a fiber that sleeps 10 ms, alone and beside a fiber parked in a read
;;; with a receive timeout, and whether that read parks.
(defun now () (/ (get-internal-real-time) internal-time-units-per-second 1.0d0))

(defun with-heartbeat (waiter)
  (let* ((done nil) (ticks 0) (start (now))
         (w (egcl-fiber:make-fiber (lambda () (unwind-protect (funcall waiter) (setf done t)))))
         (b (egcl-fiber:make-fiber (lambda () (loop until done do (incf ticks) (egcl-fiber:fiber-sleep 0.01))))))
    (list (first (egcl-fiber:run-fibers (list w b) :carrier-count 1)) ticks (- (now) start))))

(defvar *l* (egcl-sockets:socket-listen "127.0.0.1" 0 :backlog 8))
(defvar *c* (egcl-sockets:socket-connect "127.0.0.1" (nth-value 1 (egcl-sockets:socket-local-name *l*))))
(defvar *s* (egcl-sockets:socket-accept *l*))

(format t "sleep alone: ~S~%" (with-heartbeat (lambda () (egcl-fiber:fiber-sleep 0.3) :slept)))
(egcl::%socket-read-timeout *c* 300)
(format t "read with timeout: ~S~%"
        (with-heartbeat (lambda () (handler-case (read-byte *c*) (egcl-ext:io-timeout () :timeout)))))
(format t "park result: ~S~%"
        (first (egcl-fiber:run-fibers
                (list (egcl-fiber:make-fiber
                       (lambda ()
                         (egcl-sockets::%park-on (egcl-sockets::live-handle *c*) 0
                                                 (+ (egcl-sockets::%microseconds) 200000)))))
                :carrier-count 1)))
(let ((th (egcl-thread:make-thread (lambda () (sleep 2)))))
  (format t "read with timeout, another thread: ~S~%"
          (with-heartbeat (lambda () (handler-case (read-byte *c*) (egcl-ext:io-timeout () :timeout)))))
  (egcl-thread:join-thread th))
(egcl::%socket-read-timeout *c* nil)
(finish-output)
