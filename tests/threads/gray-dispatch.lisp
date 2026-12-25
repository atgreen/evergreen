;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Start the first Gray input, output and flush calls together.
(require :egcl-concurrency)
(defpackage :profile-tests (:use :cl :egcl-concurrency :egcl-sockets))
(in-package :profile-tests)

(defun exchange (stream client gate)
  (unwind-protect
       (let ((buf (make-array 64 :element-type '(unsigned-byte 8)
                                :initial-element (if client 42 0))))
         (wait-on-gate gate)
         (when client
           (write-sequence buf stream)
           (finish-output stream)
           (fill buf 0))
         (assert (= 64 (read-sequence buf stream)))
         (assert (every (lambda (b) (= b 42)) buf))
         (unless client
           (write-sequence buf stream)
           (finish-output stream))
         :ok)
    (close stream)))

(let* ((listener (socket-listen "127.0.0.1" 0))
       (port (nth-value 1 (socket-local-name listener)))
       (gate (make-gate))
       (workers nil))
  (flet ((start (stream client)
           (push (egcl-thread:make-thread (lambda () (exchange stream client gate))) workers)))
    (unwind-protect
         (dotimes (i 3)
           (start (socket-connect "127.0.0.1" port) t)
           (start (socket-accept listener) nil))
      (socket-close listener)
      (open-gate gate))
    (dolist (thread workers) (assert (eq :ok (egcl-thread:join-thread thread))))))
(write-line "gray dispatch passed")
