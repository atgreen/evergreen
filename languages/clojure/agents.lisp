;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Exactly one worker owns a nonempty runnable queue. The queue and
;; publication of the new value are protected, never the user action.
(defstruct agent state options handler mode failure head tail busy (lock (egcl-thread:make-mutex)))
(defstruct (action (:constructor action (target fn args bindings))) target fn args bindings)
(defvar *agent-var* (list nil "clojure.core/*agent*" (map-literal (keyword-name "dynamic") :true)))
(defvar *running-agent* nil)
(defvar *nested-actions* nil)

(defun agent-read (agent)
  (egcl-thread:with-mutex ((agent-lock agent)) (agent-state agent)))

(defun agent-error (agent)
  (egcl-thread:with-mutex ((agent-lock agent)) (agent-failure agent)))

(defun next-action (agent)
  (egcl-thread:with-mutex ((agent-lock agent))
    (if (or (agent-failure agent) (null (agent-head agent)))
        (progn (setf (agent-busy agent) nil) nil)
        (prog1 (pop (agent-head agent))
          (unless (agent-head agent) (setf (agent-tail agent) nil))))))

(defun run-action (job)
  (let* ((agent (action-target job))
         (*running-agent* agent)
         (*nested-actions* nil)
         (*dynamic-bindings* (cons (dynamic-binding *agent-var* agent) (action-bindings job))))
    (handler-case
        (let* ((old (agent-read agent))
               (value (apply (call-target (action-fn job)) old (action-args job))))
          (validate-state (get-validator agent) value)
          (egcl-thread:with-mutex ((agent-lock agent)) (setf (agent-state agent) value))
          (notify-watches agent old value)
          (dolist (pending (nreverse *nested-actions*)) (queue-action pending)))
      (error (cause)
        (when (agent-handler agent)
          (ignore-errors (funcall (call-target (agent-handler agent)) agent cause)))
        (when (eq (agent-mode agent) (keyword-name "fail"))
          (egcl-thread:with-mutex ((agent-lock agent)) (setf (agent-failure agent) cause)))))))

(defun start-agent-worker (agent)
  ;; Called with the lock held, including on restart.
  (when (and (agent-head agent) (not (agent-busy agent)))
    (setf (agent-busy agent) t)
    (handler-case
        (egcl-thread:make-thread
         (lambda () (loop for job = (next-action agent) while job do (run-action job)))
         :name "egclj agent")
      (error (cause) (setf (agent-busy agent) nil) (error cause)))))

(defun queue-action (job)
  (let ((agent (action-target job)) (cell (list job)))
    (egcl-thread:with-mutex ((agent-lock agent))
      (if (agent-tail agent)
          (setf (cdr (agent-tail agent)) cell)
          (setf (agent-head agent) cell))
      (setf (agent-tail agent) cell)
      (unless (agent-failure agent) (start-agent-worker agent)))))

(defun dispatch-action (job)
  ;; A send inside another action must wait for its parent's success.
  (if *running-agent* (push job *nested-actions*) (queue-action job)))

(defun send-action (agent fn &rest args)
  (when (agent-error agent) (error "agent is failed"))
  (let ((job (action agent fn args *dynamic-bindings*)))
    (if *transaction* (push job (transaction-actions *transaction*)) (dispatch-action job)))
  agent)

(defun await-agents (ms agents)
  ;; Insert a marker after all earlier sends. Later sends do not extend
  ;; the wait. All markers share a deadline.
  (when (or *transaction* *running-agent*) (error "cannot await in dosync or an agent action"))
  (let ((deadline (and ms (+ (get-internal-real-time)
                             (* (require-number ms) (/ internal-time-units-per-second 1000d0)))))
        (markers (loop for agent in agents collect
                   (let ((gate (egcl-concurrency:make-gate)))
                     (send-action agent (lambda (state) (egcl-concurrency:open-gate gate) state))
                     gate))))
    (dolist (gate markers :true)
      (unless (egcl-concurrency:wait-on-gate
               gate :timeout (and deadline (max 0d0 (/ (- deadline (get-internal-real-time))
                                                       internal-time-units-per-second))))
        (return :false)))))

(defun new-agent (state &rest options)
  (let* ((handler (getf options (keyword-name "error-handler")))
         (mode (getf options (keyword-name "error-mode")
                     (keyword-name (if handler "continue" "fail")))))
    (unless (member mode (list (keyword-name "continue") (keyword-name "fail")))
      (error "invalid agent error mode"))
    (loop for (key value) on options by #'cddr do
      (unless (member key (list (keyword-name "error-mode") (keyword-name "error-handler")
                                (keyword-name "validator") (keyword-name "meta")))
        (error "unsupported agent option ~A" key)))
    (make-agent :state state :handler handler :mode mode
                :options (initial-ref-options state options))))

(defun restart-agent (agent value &rest options)
  ;; A validator may read the agent. Recheck failure under the lock in
  ;; case another caller restarted it while validation was running.
  (unless (agent-error agent) (error "agent has not failed"))
  (validate-state (get-validator agent) value)
  (egcl-thread:with-mutex ((agent-lock agent))
    (unless (agent-failure agent) (error "agent has not failed"))
    (when (eq (getf options (keyword-name "clear-actions")) :true)
      (setf (agent-head agent) nil (agent-tail agent) nil))
    (setf (agent-state agent) value (agent-failure agent) nil)
    (start-agent-worker agent))
  value)

(defun agent-procedures (bind)
  (funcall bind "agent" #'new-agent)
  (funcall bind "send" #'send-action)
  (funcall bind "send-off" #'send-action)
  (funcall bind "agent-error" #'agent-error)
  (funcall bind "error-mode" #'agent-mode)
  (funcall bind "error-handler" #'agent-handler)
  (funcall bind "restart-agent" #'restart-agent)
  (funcall bind "await" (lambda (&rest agents) (await-agents nil agents) nil))
  (funcall bind "await-for" (lambda (ms &rest agents) (await-agents ms agents))))
