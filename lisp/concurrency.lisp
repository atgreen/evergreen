;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-CONCURRENCY: semaphores, queues, mailboxes and gates on top of
;;; EGCL-THREAD, with the interfaces of SB-THREAD's semaphores and
;;; SB-CONCURRENCY. EGCL-THREAD exports the semaphore operations too, as
;;; SB-THREAD does. Every object guards its state with one mutex and
;;; waits on one condition variable; the queue is therefore not lock-free
;;; as SB-CONCURRENCY's is, but has the same results. See
;;; docs/developer/concurrency.md.

(defpackage :egcl-concurrency
  (:use :common-lisp)
  (:export
   ;; Semaphores (SB-THREAD)
   #:semaphore #:semaphore-p #:make-semaphore #:semaphore-name #:semaphore-count
   #:semaphore-waitcount #:signal-semaphore #:wait-on-semaphore #:try-semaphore
   #:semaphore-notification #:make-semaphore-notification #:semaphore-notification-p
   #:semaphore-notification-status #:clear-semaphore-notification
   ;; Queues (SB-CONCURRENCY)
   #:queue #:queuep #:make-queue #:queue-name #:enqueue #:dequeue #:queue-count
   #:queue-empty-p #:list-queue-contents
   ;; Mailboxes (SB-CONCURRENCY)
   #:mailbox #:mailboxp #:make-mailbox #:mailbox-name #:mailbox-count #:mailbox-empty-p
   #:send-message #:receive-message #:receive-message-no-hang #:receive-pending-messages
   #:list-mailbox-messages
   ;; Gates (SB-CONCURRENCY)
   #:gate #:gatep #:make-gate #:gate-name #:gate-open-p #:open-gate #:close-gate
   #:wait-on-gate))

(in-package :egcl-concurrency)

(defun check-name (name)
  (unless (or (null name) (stringp name))
    (error 'type-error :datum name :expected-type '(or null string)))
  name)

(defun check-count (n)
  (unless (typep n '(integer 0))
    (error 'type-error :datum n :expected-type '(integer 0)))
  n)

(defun deadline (timeout)
  ;; Internal real time after which a wait gives up, or NIL to wait forever.
  (unless (or (null timeout) (and (realp timeout) (not (minusp timeout))))
    (error 'type-error :datum timeout :expected-type '(or null (real 0))))
  (and timeout (+ (get-internal-real-time)
                  (ceiling (* timeout internal-time-units-per-second)))))

(defun remaining (deadline)
  ;; Seconds left before DEADLINE (NIL means forever), or NIL once it passed.
  (if deadline
      (let ((left (- deadline (get-internal-real-time))))
        (and (plusp left) (/ left internal-time-units-per-second)))
      :forever))

(defmacro waiting ((mutex cv deadline) test &body success)
  ;; Holding MUTEX, wait on CV until TEST is true, then run SUCCESS. On
  ;; timeout return NIL. Spurious wakeups retest.
  (let ((left (gensym "LEFT")))
    `(loop
       (when ,test (return (progn ,@success)))
       (let ((,left (remaining ,deadline)))
         (unless ,left (return nil))
         (egcl-thread:condition-wait ,cv ,mutex
                                     :timeout (if (eq ,left :forever) nil ,left))))))

;;; Semaphores

(defstruct (semaphore (:constructor %make-semaphore (name count))
                      (:predicate semaphore-p) (:copier nil))
  (name nil :read-only t)
  (count 0)
  (waitcount 0)
  (mutex (egcl-thread:make-mutex :name "semaphore") :read-only t)
  (queue (egcl-thread:make-condition-variable :name "semaphore") :read-only t))

(defmethod print-object ((s semaphore) stream)
  (print-unreadable-object (s stream :type t :identity t)
    (format stream "~@[~S ~]count: ~D" (semaphore-name s) (semaphore-count s))))

(defstruct (semaphore-notification (:constructor make-semaphore-notification ())
                                   (:copier nil))
  (status nil))

(defun clear-semaphore-notification (notification)
  (setf (semaphore-notification-status notification) nil)
  notification)

(defun make-semaphore (&key name (count 0))
  (%make-semaphore (check-name name) (check-count count)))

(defun signal-semaphore (semaphore &optional (n 1))
  (check-count n)
  (let ((mutex (semaphore-mutex semaphore)))
    (egcl-thread:with-mutex (mutex)
      (incf (semaphore-count semaphore) n)
      (if (= n 1)
          (egcl-thread:condition-notify (semaphore-queue semaphore))
          (egcl-thread:condition-broadcast (semaphore-queue semaphore)))))
  nil)

(defun take (semaphore n notification)
  (let ((count (decf (semaphore-count semaphore) n)))
    (when notification
      (setf (semaphore-notification-status notification) t))
    count))

(defun check-notification (notification)
  (when (and notification (semaphore-notification-status notification))
    (error "Semaphore notification ~S is already set" notification)))

(defun wait-on-semaphore (semaphore &key (n 1) timeout notification)
  "Decrement the count of SEMAPHORE by N, waiting until that is possible
or TIMEOUT seconds pass. Return the new count, or NIL on timeout."
  (check-count n)
  (check-notification notification)
  (let ((deadline (deadline timeout)) (mutex (semaphore-mutex semaphore)))
    (egcl-thread:with-mutex (mutex)
      (if (>= (semaphore-count semaphore) n)
          (take semaphore n notification)
          (progn
            (incf (semaphore-waitcount semaphore))
            (unwind-protect
                 (waiting (mutex (semaphore-queue semaphore) deadline)
                     (>= (semaphore-count semaphore) n)
                   (take semaphore n notification))
              (decf (semaphore-waitcount semaphore))))))))

(defun try-semaphore (semaphore &optional (n 1) notification)
  "Decrement the count of SEMAPHORE by N if that needs no wait. Return
the new count, or NIL."
  (check-count n)
  (check-notification notification)
  (egcl-thread:with-mutex ((semaphore-mutex semaphore))
    (when (>= (semaphore-count semaphore) n)
      (take semaphore n notification))))

;;; Queues: a FIFO of a head and a tail cons.

(defstruct (queue (:constructor %make-queue (name)) (:predicate queuep) (:copier nil))
  (name nil :read-only t)
  (head nil)
  (tail nil)
  (count 0)
  (mutex (egcl-thread:make-mutex :name "queue") :read-only t))

(defmethod print-object ((q queue) stream)
  (print-unreadable-object (q stream :type t :identity t)
    (format stream "~@[~S ~]count: ~D" (queue-name q) (queue-count q))))

(defun put (queue value)
  ;; Hold the queue's mutex.
  (let ((cell (list value)))
    (if (queue-tail queue)
        (setf (cdr (queue-tail queue)) cell)
        (setf (queue-head queue) cell))
    (setf (queue-tail queue) cell)
    (incf (queue-count queue))
    value))

(defun take-first (queue)
  ;; Hold the queue's mutex. Return the first value and T, or NIL and NIL.
  (let ((cell (queue-head queue)))
    (if cell
        (progn
          (setf (queue-head queue) (cdr cell))
          (unless (cdr cell) (setf (queue-tail queue) nil))
          (decf (queue-count queue))
          (values (car cell) t))
        (values nil nil))))

(defun make-queue (&key name initial-contents)
  (let ((queue (%make-queue (check-name name))))
    (map nil (lambda (x) (put queue x)) initial-contents)
    queue))

(defun enqueue (value queue)
  (egcl-thread:with-mutex ((queue-mutex queue))
    (put queue value)))

(defun dequeue (queue)
  "Remove the oldest value of QUEUE. Return it and T, or NIL and NIL."
  (egcl-thread:with-mutex ((queue-mutex queue))
    (take-first queue)))

(defun queue-empty-p (queue)
  (zerop (queue-count queue)))

(defun list-queue-contents (queue)
  (egcl-thread:with-mutex ((queue-mutex queue))
    (copy-list (queue-head queue))))

;;; Mailboxes: a queue whose readers can wait for a message.

(defstruct (mailbox (:constructor %make-mailbox (name queue)) (:predicate mailboxp)
                    (:copier nil))
  (name nil :read-only t)
  (queue nil :read-only t)
  (ready (egcl-thread:make-condition-variable :name "mailbox") :read-only t))

(defmethod print-object ((m mailbox) stream)
  (print-unreadable-object (m stream :type t :identity t)
    (format stream "~@[~S ~]count: ~D" (mailbox-name m) (mailbox-count m))))

(defun make-mailbox (&key name initial-contents)
  (%make-mailbox (check-name name) (make-queue :initial-contents initial-contents)))

(defun mailbox-count (mailbox) (queue-count (mailbox-queue mailbox)))
(defun mailbox-empty-p (mailbox) (queue-empty-p (mailbox-queue mailbox)))
(defun list-mailbox-messages (mailbox) (list-queue-contents (mailbox-queue mailbox)))

(defun send-message (mailbox message)
  (let ((queue (mailbox-queue mailbox)))
    (egcl-thread:with-mutex ((queue-mutex queue))
      (put queue message)
      (egcl-thread:condition-notify (mailbox-ready mailbox))))
  message)

(defun receive-message (mailbox &key timeout)
  "Remove the oldest message, waiting for one until TIMEOUT seconds pass.
Return it and T, or NIL and NIL on timeout."
  (let* ((queue (mailbox-queue mailbox)) (deadline (deadline timeout))
         (mutex (queue-mutex queue)))
    (let ((got (egcl-thread:with-mutex (mutex)
                 (waiting (mutex (mailbox-ready mailbox) deadline)
                     (queue-head queue)
                   (list (take-first queue))))))
      (if got (values (car got) t) (values nil nil)))))

(defun receive-message-no-hang (mailbox)
  (dequeue (mailbox-queue mailbox)))

(defun receive-pending-messages (mailbox &optional n)
  "Remove and return, oldest first, up to N messages (all if N is NIL)."
  (unless (or (null n) (typep n '(integer 0)))
    (error 'type-error :datum n :expected-type '(or null (integer 0))))
  (let ((queue (mailbox-queue mailbox)) (out nil))
    (egcl-thread:with-mutex ((queue-mutex queue))
      (loop while (and (queue-head queue) (or (null n) (plusp n)))
            do (push (take-first queue) out)
               (when n (decf n))))
    (nreverse out)))

;;; Gates: threads wait until another opens the gate.

(defstruct (gate (:constructor %make-gate (name open)) (:predicate gatep) (:copier nil))
  (name nil :read-only t)
  (open nil)
  (mutex (egcl-thread:make-mutex :name "gate") :read-only t)
  (changed (egcl-thread:make-condition-variable :name "gate") :read-only t))

(defun make-gate (&key name open)
  (%make-gate (check-name name) (and open t)))

(defun gate-open-p (gate) (gate-open gate))

(defun open-gate (gate)
  "Open GATE, waking its waiters. Return true if it was closed."
  (egcl-thread:with-mutex ((gate-mutex gate))
    (prog1 (not (gate-open gate))
      (setf (gate-open gate) t)
      (egcl-thread:condition-broadcast (gate-changed gate)))))

(defun close-gate (gate)
  "Close GATE. Return true if it was open."
  (egcl-thread:with-mutex ((gate-mutex gate))
    (prog1 (gate-open gate)
      (setf (gate-open gate) nil))))

(defun wait-on-gate (gate &key timeout)
  "Wait until GATE is open or TIMEOUT seconds pass. Return true if open."
  (let ((deadline (deadline timeout)) (mutex (gate-mutex gate)))
    (egcl-thread:with-mutex (mutex)
      (waiting (mutex (gate-changed gate) deadline) (gate-open gate) t))))

;;; SB-THREAD keeps semaphores beside mutexes; so does EGCL-THREAD.
(let ((names '(semaphore semaphore-p make-semaphore semaphore-name semaphore-count
               semaphore-waitcount signal-semaphore wait-on-semaphore try-semaphore
               semaphore-notification make-semaphore-notification semaphore-notification-p
               semaphore-notification-status clear-semaphore-notification)))
  (import names :egcl-thread)
  (export names :egcl-thread))

(in-package :cl-user)
