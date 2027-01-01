;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct ref-options metadata validator (watches (list nil)) root-lock)
(defstruct (atomic-ref (:constructor atomic-ref (cell options))) cell options)

(defun reference-options (ref)
  (cond ((atomic-ref-p ref) (atomic-ref-options ref))
        ((tx-ref-p ref) (tx-ref-options ref))
        ((agent-p ref) (agent-options ref))
        ((consp ref) (var-options ref))
        (t (error "expected a reference"))))

(defun validate-state (validator value)
  (when (and validator (member (funcall (call-target validator) value) '(nil :false)))
    (error 'invalid-reference-state :format-control "Invalid reference state")))

(defun initial-ref-options (value options)
  (let* ((args (when options (build-map options nil)))
         (meta (lookup args (keyword-name "meta")))
         (validator (lookup args (keyword-name "validator"))))
    (when (eq meta :false) (setf meta nil))
    (when (eq validator :false) (setf validator nil))
    (unless (or (null meta) (and (pmap-p meta) (not (pmap-set-p meta))))
      (error "expected a metadata map or nil"))
    (validate-state validator value)
    (make-ref-options :metadata meta :validator validator)))

(defun new-atom (value &rest options)
  (atomic-ref (list value) (initial-ref-options value options)))

(defun get-validator (ref)
  (ref-options-validator (reference-options ref)))

(defun set-validator (ref validator)
  (let ((options (reference-options ref)))
    (flet ((install (value)
             (unless (and (consp ref) (unbound-root-p value))
               (validate-state validator value))
             (setf (ref-options-validator options) validator)))
      (if (consp ref)
          (egcl-thread:with-mutex ((ref-options-root-lock options)) (install (car ref)))
          (install (dereference ref)))))
  nil)

(defun change-watch (ref key &optional (fn nil add))
  (when (and fn (not (callable-p fn))) (error "expected a watch function"))
  (loop with cell = (ref-options-watches (reference-options ref))
        for old = (car cell)
        for new = (if add (put old key fn) (without-key old key))
        when (eq old (egcl-ext:cas (car cell) old new)) return ref))

(defun notify-watches (ref old new)
  ;; Callbacks can remove themselves or update the same reference.
  ;; Each publication visits a single immutable snapshot.
  (let ((watches (car (ref-options-watches (reference-options ref)))))
    (when watches
      (each-entry watches
        (lambda (key fn) (when fn (funcall (call-target fn) key ref old new)))))))

;; Reads and writes are visible between threads, but a read followed
;; by an update is not an atomic operation. Never retry the user's fn.
(defstruct (volatile-ref (:constructor volatile-ref (value)))
  value (lock (egcl-thread:make-mutex :name "egclj volatile")))

(defun volatile-read (ref)
  (egcl-thread:with-mutex ((volatile-ref-lock ref))
    (volatile-ref-value ref)))

(defun volatile-reset (ref value)
  (egcl-thread:with-mutex ((volatile-ref-lock ref))
    (setf (volatile-ref-value ref) value)))

(defun compare-and-set (ref old new)
  (let ((cell (atomic-ref-cell ref)))
    (validate-state (get-validator ref) new)
    (if (eq old (egcl-ext:cas (car cell) old new))
        (progn (notify-watches ref old new) :true)
        :false)))

(defun swap-atom (ref fn args pair-p)
  ;; Evaluate outside a lock. If a competing update won, run the function
  ;; again against the newly published value.
  (loop with cell = (atomic-ref-cell ref)
        for old = (car cell) for new = (apply (call-target fn) old args)
        when (eq :true (compare-and-set ref old new))
          return (if pair-p (make-vec old new) new)))

(defun reset-atom (ref new pair-p)
  ;; A reset proposes a single value even if a writer races the exchange.
  (let ((cell (atomic-ref-cell ref)))
    (validate-state (get-validator ref) new)
    (loop for old = (car cell)
          when (eq old (egcl-ext:cas (car cell) old new)) do
            (notify-watches ref old new)
            (return (if pair-p (make-vec old new) new)))))

(defstruct (completion (:constructor completion (future-p)))
  future-p worker (gate (egcl-concurrency:make-gate)) (answer (list nil)))

(defvar *monitors* (make-hash-table :test 'eq :weakness :key))
(defvar *monitor-lock* (egcl-thread:make-mutex :name "egclj monitor table"))

(defun call-with-monitor (object body)
  (unless object (error "locking requires a non-nil object"))
  ;; Hold the table mutex only for lookup. Nested locking on the same
  ;; object is recursive, and unrelated objects can proceed independently.
  (let ((monitor (egcl-thread:with-mutex (*monitor-lock*)
                   (or (gethash object *monitors*)
                       (setf (gethash object *monitors*)
                             (egcl-thread:make-mutex :recursive t))))))
    (egcl-thread:with-mutex (monitor) (funcall body))))

(defvar *running-future* nil)

(defun promise-p (x)
  (and (completion-p x) (not (completion-future-p x))))

(defun deliver-answer (target status value)
  ;; The enclosing pair distinguishes an unresolved result from nil.
  (let ((cell (completion-answer target)))
    (when (null (egcl-ext:cas (car cell) nil (cons status value)))
      (egcl-concurrency:open-gate (completion-gate target))
      target)))

(defun submit-future (thunk)
  (let ((bindings *dynamic-bindings*) (target (completion t)))
    (setf (completion-worker target)
          (egcl-thread:make-thread
           (lambda ()
             (catch target
               (let ((*dynamic-bindings* bindings) (*running-future* target))
                 (unless (car (completion-answer target))
                   (handler-case (deliver-answer target t (funcall (call-target thunk)))
                     (error (cause) (deliver-answer target nil cause))))))
             nil)
           :name "egclj future"))
    target))

(defun require-future (x)
  (unless (and (completion-p x) (completion-future-p x)) (error "expected a future"))
  x)

(defun cancel-future (target)
  ;; Cancellation competes with success and failure for the same slot.
  ;; Only the winner interrupts the worker. It may already have exited,
  ;; or it may still be starting up outside the dynamic catch.
  (unless (deliver-answer (require-future target) :cancelled nil)
    (return-from cancel-future :false))
  (ignore-errors
    (egcl-thread:interrupt-thread (completion-worker target)
      (lambda () (when (eq *running-future* target) (throw target nil)))))
  :true)

(defun wait-result (target &optional timeout default)
  (if (egcl-concurrency:wait-on-gate (completion-gate target)
                                     :timeout (and timeout (/ (require-number timeout) 1000d0)))
      (let ((answer (car (completion-answer target))))
        (case (car answer)
          (:cancelled (error "future cancelled"))
          ((nil) (error (exception-info "future failed" (map-literal) (cdr answer))))
          (otherwise (cdr answer))))
      default))

(defstruct (delayed (:constructor make-delay (thunk)))
  thunk value failure running (lock (egcl-thread:make-mutex :recursive t)))

(defun force-delay (x)
  (unless (delayed-p x) (return-from force-delay x))
  ;; A failed delay is realized too. Retain the original condition so
  ;; every caller sees the same exception, even after the body is released.
  (egcl-thread:with-mutex ((delayed-lock x))
    (when (delayed-running x) (error "recursive delay"))
    (when (delayed-thunk x)
      (setf (delayed-running x) t)
      (unwind-protect
           (progn
             (handler-case (setf (delayed-value x) (funcall (call-target (delayed-thunk x))))
               (error (cause) (setf (delayed-failure x) cause)))
             (setf (delayed-thunk x) nil))
        (setf (delayed-running x) nil)))
    (when (delayed-failure x) (error (delayed-failure x)))
    (delayed-value x)))

(defun realized-p (x)
  (cond ((completion-p x) (egcl-concurrency:gate-open-p (completion-gate x)))
        ((delayed-p x) (null (delayed-thunk x)))
        ((deferred-p x) (null (deferred-thunk x)))
        (t (error "expected a delay, future, promise or lazy sequence"))))

(defun parallel-results (jobs)
  (deferred
   (lambda ()
     ;; Each future uses a native worker. Start at most four ahead per
     ;; traversal. Delayed submissions keep retries from rerunning work.
     (let* ((first (as-seq jobs)) (ahead first))
       (loop repeat 4 while ahead do
         (force-delay (seq-head ahead))
         (setf ahead (seq-next ahead)))
       (flet ((result-of (job) (wait-result (force-delay job))))
         (cond (ahead (seq-pair (result-of (seq-head first))
                                (parallel-results (seq-tail first))))
               (first (lazy-map #'result-of first))))))))

(defun parallel-map (fn xs &rest more)
  (flet ((job (&rest args)
           (make-delay
            (lambda () (submit-future (lambda () (apply (call-target fn) args)))))))
    (parallel-results (apply #'lazy-map #'job xs more))))

(defun parallel-calls (&rest functions)
  (parallel-map (lambda (fn) (funcall (call-target fn))) (persistent-list functions)))

(defvar *taps* (new-atom (set-literal)))
(defvar *tap-queue* (egcl-concurrency:make-queue))
(defvar *tap-lock* (egcl-thread:make-mutex :name "egclj taps"))
(defvar *tap-worker* nil)

(defun change-tap (operation fn)
  (swap-atom *taps* operation (list fn) nil)
  nil)

(defun drain-taps ()
  ;; One worker per nonempty queue. Snapshot the subscribers for each
  ;; value, then allow callbacks to register, remove or tap recursively.
  (loop
    (let ((value (egcl-thread:with-mutex (*tap-lock*)
                   (when (egcl-concurrency:queue-empty-p *tap-queue*)
                     (setf *tap-worker* nil)
                     (return))
                   (egcl-concurrency:dequeue *tap-queue*))))
      (each-entry (dereference *taps*)
                  (lambda (fn ignored)
                    (declare (ignore ignored))
                    (ignore-errors (funcall (call-target fn) value)))))))

(defun tap-value (value)
  (egcl-thread:with-mutex (*tap-lock*)
    (when (>= (egcl-concurrency:queue-count *tap-queue*) 1024)
      (return-from tap-value :false))
    (unless *tap-worker*
      (setf *tap-worker* (egcl-thread:make-thread #'drain-taps :name "egclj tap")))
    (egcl-concurrency:enqueue value *tap-queue*)
    :true))

(defun concurrency-procedures (bind)
  (funcall bind "add-tap" (lambda (fn) (change-tap #'conj-one fn)))
  (funcall bind "remove-tap" (lambda (fn) (change-tap #'disj-items fn)))
  (funcall bind "tap>" #'tap-value)
  (funcall bind "pmap" #'parallel-map)
  (funcall bind "pcalls" #'parallel-calls)
  (funcall bind "delay?" (lambda (x) (if (delayed-p x) :true :false)))
  (funcall bind "force" #'force-delay)
  (funcall bind "identical?" (lambda (x y) (if (eq x y) :true :false)))
  (funcall bind "volatile!" #'volatile-ref)
  (funcall bind "volatile?" (lambda (x) (if (volatile-ref-p x) :true :false)))
  (funcall bind "vreset!" #'volatile-reset)
  (funcall bind "atom" #'new-atom)
  (funcall bind "get-validator" #'get-validator)
  (funcall bind "set-validator!" #'set-validator)
  (funcall bind "add-watch" (lambda (ref key fn) (change-watch ref key fn)))
  (funcall bind "remove-watch" (lambda (ref key) (change-watch ref key)))
  (funcall bind "compare-and-set!" #'compare-and-set)
  (funcall bind "swap!" (lambda (ref fn &rest args) (swap-atom ref fn args nil)))
  (funcall bind "swap-vals!" (lambda (ref fn &rest args) (swap-atom ref fn args t)))
  (funcall bind "reset!" (lambda (ref x) (reset-atom ref x nil)))
  (funcall bind "reset-vals!" (lambda (ref x) (reset-atom ref x t)))
  (funcall bind "future-call" #'submit-future)
  (funcall bind "future-cancel" #'cancel-future)
  (funcall bind "future-cancelled?"
           (lambda (x)
             (if (eq :cancelled (caar (completion-answer (require-future x)))) :true :false)))
  (funcall bind "future-done?" (lambda (x) (if (realized-p (require-future x)) :true :false)))
  (funcall bind "future?" (lambda (x)
                            (if (and (completion-p x) (completion-future-p x)) :true :false)))
  (funcall bind "promise" (lambda () (completion nil)))
  (funcall bind "deliver" (lambda (p value) (funcall (call-target p) value)))
  (funcall bind "realized?" (lambda (x) (if (realized-p x) :true :false))))
