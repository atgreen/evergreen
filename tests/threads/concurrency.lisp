;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with concurrency.expected.
;;;
;;; EGCL-CONCURRENCY (lisp/concurrency.lisp): semaphores, queues, mailboxes
;;; and gates, with SB-THREAD's and SB-CONCURRENCY's results.

(require :egcl-concurrency)
(defpackage :concurrency-tests (:use :cl :egcl-concurrency))
(in-package :concurrency-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))
(defun spawn (fn) (egcl-thread:make-thread fn))
(defun join (thread) (egcl-thread:join-thread thread))

;; Semaphores: counts, timeouts, TRY-SEMAPHORE and notifications.
(check "semaphore" (let ((s (make-semaphore :name "s" :count 2)))
                     (list (semaphore-p s) (semaphore-name s) (wait-on-semaphore s) (try-semaphore s)
                           (try-semaphore s) (wait-on-semaphore s :timeout 0.01)
                           (progn (signal-semaphore s 3) (semaphore-count s))
                           (wait-on-semaphore s :n 3) (semaphore-count s))))
(check "semaphore-thread-symbols" (list (eq 'make-semaphore 'egcl-thread:make-semaphore)
                                        (eq 'signal-semaphore 'egcl-thread:signal-semaphore)))
(check "notification" (let ((s (make-semaphore :count 1)) (n (make-semaphore-notification)))
                        (list (semaphore-notification-status n) (wait-on-semaphore s :notification n)
                              (semaphore-notification-status n)
                              (handler-case (try-semaphore s 1 n) (error () :already-set))
                              (semaphore-notification-status (clear-semaphore-notification n)))))
(check "bad-count" (handler-case (make-semaphore :count -1) (type-error () :type-error)))
;; A waiter wakes on a signal from another thread.
(check "semaphore-wake" (let* ((s (make-semaphore)) (th (spawn (lambda () (wait-on-semaphore s :timeout 10)))))
                          (sleep 0.05)
                          (signal-semaphore s)
                          (list (join th) (semaphore-count s))))
;; Producers and consumers hand off 40000 permits exactly.
(check "semaphore-contention" (let* ((s (make-semaphore)) (got (list 0))
                                     (consumers (loop repeat 4 collect
                                                  (spawn (lambda () (dotimes (i 10000) (wait-on-semaphore s) (egcl-ext:atomic-incf (car got))) :ok))))
                                     (producers (loop repeat 4 collect
                                                  (spawn (lambda () (dotimes (i 10000) (signal-semaphore s)) :ok)))))
                                (list (mapcar #'join producers) (mapcar #'join consumers) (car got) (semaphore-count s) (semaphore-waitcount s))))

;; Queues: FIFO order, NIL as a value, and counts.
(check "queue" (let ((q (make-queue :name "q" :initial-contents '(1 2))))
                 (enqueue nil q) (enqueue 3 q)
                 (list (queuep q) (queue-name q) (queue-count q) (list-queue-contents q)
                       (multiple-value-list (dequeue q)) (multiple-value-list (dequeue q))
                       (multiple-value-list (dequeue q)) (multiple-value-list (dequeue q))
                       (multiple-value-list (dequeue q)) (queue-empty-p q))))
(check "queue-threads" (let* ((q (make-queue))
                              (ths (loop for k below 4 collect (let ((k k)) (spawn (lambda () (dotimes (i 5000) (enqueue (+ (* k 5000) i) q))))))))
                         (mapc #'join ths)
                         (let ((items (loop for (v found) = (multiple-value-list (dequeue q)) while found collect v)))
                           (list (length items) (= (length items) (length (remove-duplicates items))) (reduce #'+ items)))))

;; Mailboxes: blocking receive, timeouts and batches.
(check "mailbox" (let ((m (make-mailbox :name "m" :initial-contents '(a b))))
                   (send-message m nil) (send-message m 'c)
                   (list (mailboxp m) (mailbox-name m) (mailbox-count m) (list-mailbox-messages m)
                         (multiple-value-list (receive-message m))
                         (multiple-value-list (receive-message-no-hang m))
                         (receive-pending-messages m 1) (receive-pending-messages m)
                         (multiple-value-list (receive-message-no-hang m))
                         (multiple-value-list (receive-message m :timeout 0.01))
                         (mailbox-empty-p m))))
(check "mailbox-wait" (let* ((m (make-mailbox)) (th (spawn (lambda () (multiple-value-list (receive-message m :timeout 10))))))
                        (sleep 0.05)
                        (send-message m :hello)
                        (join th)))
(check "mailbox-pipeline" (let* ((in (make-mailbox)) (out (make-mailbox))
                                 (workers (loop repeat 3 collect
                                            (spawn (lambda () (loop for x = (receive-message in) until (eq x :stop)
                                                                    do (send-message out (* x x))))))))
                            (dotimes (i 3000) (send-message in i))
                            (dotimes (i 3) (send-message in :stop))
                            (mapc #'join workers)
                            (list (mailbox-count out) (reduce #'+ (receive-pending-messages out)))))

;; Gates.
(check "gate" (let ((g (make-gate :name "g")))
                (list (gatep g) (gate-name g) (gate-open-p g) (wait-on-gate g :timeout 0.01)
                      (open-gate g) (open-gate g) (wait-on-gate g) (close-gate g) (close-gate g))))
(check "gate-wake" (let* ((g (make-gate)) (ths (loop repeat 3 collect (spawn (lambda () (wait-on-gate g :timeout 10))))))
                     (sleep 0.05)
                     (open-gate g)
                     (mapcar #'join ths)))
