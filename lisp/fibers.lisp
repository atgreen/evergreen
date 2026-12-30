;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Adapted from Evergreen lib/fibers.lisp. Keep entry values and failure
;;; packets on the Lisp heap so every join can replay the same result.
(defstruct (%fiber (:constructor %new-fiber (name entry size lock session)) (:copier nil))
  name entry size lock session id carrier group packet cancelled pins)
(defstruct (%scheduler-group (:constructor %new-group (lock finish-lock session)) (:copier nil))
  lock finish-lock session carrier-list queue fibers closed stopping finished results failure idle-error)

(defun %check-fiber (fiber)
  (unless (%fiber-p fiber)
    (error 'type-error :datum fiber :expected-type 'egcl-fiber:fiber))
  (unless (eq (%fiber-session fiber) (%thread-handle 0))
    (error "Fiber belongs to an earlier runtime session"))
  fiber)

(defun %check-group (group)
  (unless (%scheduler-group-p group)
    (error 'type-error :datum group :expected-type 'egcl-fiber:scheduler-group))
  (unless (eq (%scheduler-group-session group) (%thread-handle 0))
    (error "Scheduler group belongs to an earlier runtime session"))
  group)

(defun %current-fiber () (%thread-op :current-fiber))
(defun %fiber-can-yield-p (&optional (fiber (%current-fiber)))
  (null (%fiber-pins (%check-fiber fiber))))

(defun %fiber-pin (&optional (fiber (%current-fiber)))
  (%check-fiber fiber)
  (egcl-thread:with-mutex ((%fiber-lock fiber))
    (setf (%fiber-pins fiber) (1+ (or (%fiber-pins fiber) 0))))
  nil)

(defun %fiber-unpin (&optional (fiber (%current-fiber)))
  (%check-fiber fiber)
  (egcl-thread:with-mutex ((%fiber-lock fiber))
    (let ((depth (%fiber-pins fiber)))
      (unless depth (error 'program-error))
      (setf (%fiber-pins fiber) (and (> depth 1) (1- depth)))))
  nil)

(defun %fiber-yield ()
  (let ((fiber (%current-fiber)))
    (when (and fiber (%fiber-pins fiber)) (error 'program-error)))
  (%thread-yield))

(defun %check-pinned-wait ()
  (let ((fiber (%current-fiber)))
    (when (and fiber (%fiber-pins fiber))
      (case egcl-fiber:*pinned-blocking-action*
        (:error (error 'program-error))
        (:warn (warn "Blocking while a fiber is pinned"))))))

(defun %fiber-carrier-thread (fiber) (%fiber-carrier (%check-fiber fiber)))
(defun %fiber-state (fiber)
  (%check-fiber fiber)
  (cond ((eq fiber (%current-fiber)) :running)
        ((null (%fiber-id fiber)) :created)
        ((or (%fiber-packet fiber) (not (eq (%thread-op :status (%fiber-id fiber)) 0))) :dead)
        ((%thread-op :suspended (%fiber-id fiber)) :suspended)
        (t :runnable)))
(defun %fiber-alive-p (fiber) (not (eq :dead (%fiber-state fiber))))

(defun %cancel-fiber (fiber)
  (%check-fiber fiber)
  (setf (%fiber-cancelled fiber) t)
  (when (%fiber-id fiber) (%thread-op :cancel-fiber (%fiber-id fiber))))

(defun %fiber-cancellation-requested-p (&optional (fiber (%current-fiber)))
  (and fiber (%fiber-cancelled (%check-fiber fiber))))

(defun %check-fiber-cancellation ()
  (when (%fiber-cancellation-requested-p) (error 'egcl-fiber:fiber-cancelled))
  (values))

(defun %fiber-sleep (seconds)
  (unless (and (realp seconds) (not (minusp seconds)))
    (error 'type-error :datum seconds :expected-type '(real 0)))
  (%check-pinned-wait)
  (let ((start (%timeout-start seconds)))
    (loop
      (%check-fiber-cancellation)
      (let ((left (- seconds (/ (- (%thread-op :micros) start) 1000000))))
        (when (<= left 0) (return))
        (%thread-op :sleep (ceiling (* 1000000 (min left 60)))))))
  (%check-fiber-cancellation))

(defun %fiber-park (predicate &key timeout)
  (let ((start (%timeout-start timeout)))
    (loop
      (%check-fiber-cancellation)
      (when (funcall predicate) (return t))
      (when (%expired start timeout) (return nil))
      (%fiber-sleep (if timeout (min timeout 1/1000) 1/1000)))))

(defun %make-fiber (function &key name arguments stack-size initial-bindings)
  (unless (or (functionp function) (and (symbolp function) (fboundp function)))
    (error 'type-error :datum function :expected-type '(or function symbol)))
  (unless (or (null name) (stringp name))
    (error 'type-error :datum name :expected-type '(or null string)))
  (unless (or (null stack-size) (and (integerp stack-size) (<= 524288 stack-size 1073741824)))
    (error 'type-error :datum stack-size :expected-type '(or null (integer 524288 1073741824))))
  ;; Save the creator's streams and package in one vector rather than an
  ;; alist: every fiber's data survives until it finishes, so each
  ;; collection copies it, and a closure pays for each captured variable.
  ;; PROGV only for caller-supplied bindings.
  (let* ((saved (vector function arguments initial-bindings *registry*
                        *package* *standard-input* *standard-output* *error-output*
                        *trace-output* *debug-io* *query-io* *terminal-io*))
         (entry (lambda ()
                  (let ((*registry* (svref saved 3))
                        (*package* (svref saved 4)) (*standard-input* (svref saved 5))
                        (*standard-output* (svref saved 6)) (*error-output* (svref saved 7))
                        (*trace-output* (svref saved 8)) (*debug-io* (svref saved 9))
                        (*query-io* (svref saved 10)) (*terminal-io* (svref saved 11)))
                    (handler-case
                        (cons t (multiple-value-list
                                  (let ((function (svref saved 0))
                                        (arguments (svref saved 1))
                                        (bindings (svref saved 2)))
                                    (if bindings
                                        (progv (mapcar #'car bindings) (mapcar #'cdr bindings)
                                          (apply function arguments))
                                        (apply function arguments)))))
                      (error (condition) (cons nil condition)))))))
    (%thread-op :register-fiber (%new-fiber name entry (or stack-size 524288) (%make-mutex) (%thread-handle 0)))))

(defun %list-all-fibers ()
  (coerce (%thread-op :fibers) 'list))

(defun %print-fiber-backtrace (fiber &key (stream *standard-output*) (count 20))
  (%check-fiber fiber)
  (unless (and (integerp count) (not (minusp count)))
    (error 'type-error :datum count :expected-type '(integer 0)))
  (when (eq fiber (%current-fiber)) (error 'egcl-fiber:fiber-still-running))
  (let ((frames (when (and (%fiber-id fiber) (not (%fiber-packet fiber)))
                  (%thread-op :backtrace (%fiber-id fiber) (min count most-positive-fixnum)))))
    (format stream "Fiber ~A (~A)~%" (or (%fiber-name fiber) "<unnamed>") (%fiber-state fiber))
    (when frames (write-string frames stream)))
  (values))

(defun %fiber-error-fiber (condition) (slot-value condition :fiber))
(defun %fiber-error-cause (condition) (slot-value condition :cause))

(defun %await-fiber (fiber timeout &optional interruptible)
  (%check-fiber fiber)
  (when (eq fiber (%current-fiber)) (error "A fiber cannot join itself"))
  (let ((start (%timeout-start timeout)))
    ;; A join before submission must leave the fiber lock available to
    ;; the submitter. Only the first join consumes the native result.
    (loop
     (let ((seen (%thread-events))
           (id (%fiber-id fiber)))
      (when interruptible (%check-fiber-cancellation))
      (egcl-thread:with-mutex ((%fiber-lock fiber) :waitp nil)
        (when (%fiber-packet fiber) (return (%fiber-packet fiber)))
        (when (and id (not (eq (%thread-op :status id) 0)))
          (let ((packet (%join-execution id nil)))
            (setf (%fiber-packet fiber) packet)
            (return packet))))
      (when (%expired start timeout) (return nil))
      ;; A submitted fiber has a wait queue of its own. Park on it so
      ;; unrelated exits do not wake this joiner.
      (if id
          (%thread-op :join id timeout)
          (%thread-wait seen))))))

(defun %fiber-join (fiber &key timeout)
  (when (%fiber-alive-p fiber) (%check-pinned-wait))
  (let ((packet (%await-fiber fiber timeout t)))
    (%check-fiber-cancellation)
    (cond ((null packet) (values nil nil))
          ((car packet) (values-list (cdr packet)))
          (t (error 'egcl-fiber:fiber-error :fiber fiber :cause (cdr packet))))))

(defun %fiber-result (fiber)
  (let ((packet (%await-fiber fiber 0))) (and packet (car packet) (cdr packet))))
(defun %fiber-error-p (fiber)
  (let ((packet (%await-fiber fiber 0))) (and packet (not (car packet)))))

(defun %dispatch-fiber (fiber)
  (let* ((entry (egcl-thread:with-mutex ((%fiber-lock fiber))
                  (prog1 (%fiber-entry fiber)
                    (setf (%fiber-entry fiber) nil)))))
    (funcall entry)))

(defun %submit-fiber (group fiber)
  (%check-group group)
  (%check-fiber fiber)
  (egcl-thread:with-mutex ((%scheduler-group-lock group))
    (when (%scheduler-group-closed group) (error "Scheduler group is closed"))
    ;; Publish the carrier and handle before the entry can observe them.
    (egcl-thread:with-mutex ((%fiber-lock fiber))
      (when (%fiber-group fiber) (error "Fiber is already scheduled"))
      (let* ((queue (or (%scheduler-group-queue group) (%scheduler-group-carrier-list group)))
             (carrier (car queue))
             ;; Pass a closure: the runtime checks its layout in constant time,
             ;; but must scan every installed body to accept a global function.
             (id (%thread-op :spawn-fiber (lambda () (%dispatch-fiber fiber)) fiber (%fiber-size fiber) (%registered-key carrier)
                             (%fiber-name fiber))))
        (unless id (error "Cannot allocate fiber stack"))
        (setf (%fiber-group fiber) group)
        (setf (%fiber-carrier fiber) carrier)
        (setf (%fiber-id fiber) id)
        (setf (%scheduler-group-queue group) (cdr queue))
        (setf (%scheduler-group-fibers group) (cons fiber (%scheduler-group-fibers group))))))
  fiber)

(defun %scheduler-group-carriers (group)
  (copy-list (%scheduler-group-carrier-list (%check-group group))))

(defun %carrier-loop (group hook)
  (loop until (%scheduler-group-stopping group) do
    (when (and hook (%thread-op :idle) (not (%scheduler-group-idle-error group)))
      (handler-case (funcall hook group)
        (error (c) (setf (%scheduler-group-idle-error group) c))))
    (%thread-op :yield hook)))

(defun %start-fibers (fibers &key (carrier-count (%thread-op :parallelism)) idle-hook)
  (unless (and (integerp carrier-count) (> carrier-count 0))
    (error 'type-error :datum carrier-count :expected-type '(integer 1)))
  (when idle-hook
    (unless (or (functionp idle-hook) (and (symbolp idle-hook) (fboundp idle-hook)))
      (error 'type-error :datum idle-hook :expected-type '(or function symbol))))
  (dolist (fiber fibers)
    (unless (eq :created (%fiber-state fiber)) (error "Fiber is already scheduled")))
  (let ((group (%new-group (%make-mutex) (%make-mutex) (%thread-handle 0))))
    (handler-case
        (progn
          (dotimes (i carrier-count)
            (let ((carrier (%make-thread (lambda () (%carrier-loop group idle-hook)))))
              (setf (%scheduler-group-carrier-list group) (cons carrier (%scheduler-group-carrier-list group)))))
          (dolist (fiber fibers) (%submit-fiber group fiber))
          group)
      (error (condition)
        (ignore-errors (%finish-fibers group))
        (error condition)))))

(defun %fiber-group-done-p (group)
  (%check-group group)
  (egcl-thread:with-mutex ((%scheduler-group-lock group))
    (dolist (fiber (%scheduler-group-fibers group) t)
      (when (%fiber-alive-p fiber) (return nil)))))

(defun %finish-fibers (group)
  (%check-group group)
  (when (member (%current-thread) (%scheduler-group-carrier-list group))
    (error "An execution cannot finish its own scheduler group"))
  (egcl-thread:with-mutex ((%scheduler-group-finish-lock group))
    (unless (%scheduler-group-finished group)
      (egcl-thread:with-mutex ((%scheduler-group-lock group))
        (setf (%scheduler-group-closed group) t))
      (let ((results nil) (failure nil))
        ;; Submissions are stored newest first. Push to restore order.
        (dolist (fiber (%scheduler-group-fibers group))
          (let ((packet (%await-fiber fiber nil)))
            (push (and (car packet) (cadr packet)) results)
            (unless (car packet) (setq failure fiber))))
        (setf (%scheduler-group-stopping group) t)
        (dolist (carrier (%scheduler-group-carrier-list group))
          (%thread-op :stop-carrier (%registered-key carrier)))
        (dolist (carrier (%scheduler-group-carrier-list group)) (%join-thread carrier))
        (setf (%scheduler-group-results group) results)
        (setf (%scheduler-group-failure group) failure)
        (setf (%scheduler-group-finished group) t)))
    (when (%scheduler-group-idle-error group) (error (%scheduler-group-idle-error group)))
    (when (%scheduler-group-failure group)
      (let ((fiber (%scheduler-group-failure group)))
        (error 'egcl-fiber:fiber-error :fiber fiber :cause (cdr (%fiber-packet fiber)))))
    (copy-list (%scheduler-group-results group))))

(defun %run-fibers (fibers &key (carrier-count (%thread-op :parallelism)) idle-hook)
  (%finish-fibers (%start-fibers fibers :carrier-count carrier-count :idle-hook idle-hook)))
