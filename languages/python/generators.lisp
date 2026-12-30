;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Generators. The body of a generator function is ordinary native code
;;; running on its own thread. The caller and the generator hand control
;;; back and forth with two semaphores, so exactly one of them runs at a
;;; time and the generator has a single current suspension point. A
;;; yield anywhere, including inside try, finally and with, suspends the
;;; whole native stack of the body.

(defvar *generator* nil "The generator whose body this thread runs.")

(defun make-generator (code arguments name)
  (let ((g (%make-py-generator :name name :code code :arguments arguments :kind "generator"
                               :resume (egcl-thread:make-semaphore :name "generator resume")
                               :reply (egcl-thread:make-semaphore :name "generator reply"))))
    (setf (py-iterator-next g)
          (lambda () (handler-case (resume-generator g :next nil)
                       (py-raised (c)
                         (if (stop-iteration-p (raised-exception c)) +stop+
                             (resignal c))))))
    g))

(defun generator-wrapper (code name)
  "A function that returns a new generator instead of running CODE."
  (lambda (&rest arguments) (make-generator code arguments name)))

(defun start-generator-thread (g)
  (setf (py-generator-thread g)
        (egcl-thread:make-thread
         (lambda ()
           (egcl-thread:wait-on-semaphore (py-generator-resume g))
           (let ((*generator* g))
             (setf (py-generator-mailbox g)
                   (handler-case
                       (with-python-errors
                         (let ((first (py-generator-mailbox g)))
                           ;; Thrown in before the first next().
                           (case (car first)
                             (:throw (signal-exception (cdr first)))
                             (:close (signal-exception (make-exception "GeneratorExit"))))
                           (cons :return (apply (py-generator-code g) (py-generator-arguments g)))))
                     (py-raised (c) (cons :error c))
                     (error (c) (cons :error (translate-condition c))))))
           (egcl-thread:signal-semaphore (py-generator-reply g))
           nil)
         :name (format nil "generator ~A" (py-generator-name g)))))

;;; State machines. The compiler proved no handler inside the body can
;;; see an exception raised at a yield, so close() simply finishes the
;;; generator and throw() raises at the suspension point.

(defun make-fast-generator (step name &optional control)
  ;; CONTROL is present when the body has yield from or can suspend in a
  ;; try or with. It holds the state cell and, for the latter, the cells
  ;; of GUARDED-STEP.
  (let ((g (%make-py-generator :name name :step step :kind "generator" :control control)))
    (setf (py-iterator-next g) (lambda () (fast-next g)))
    g))

(defun guarded-step (g sent thrown control)
  ;; Deliver an exception from the body to its inline handler by
  ;; reentering at the handler's state, as often as it takes. The body
  ;; sees its own exception being handled, or else the caller's.
  (let ((state (svref control 0)) (handler (svref control 1))
        (exception (svref control 2)) (handling (svref control 3))
        (caller (car *location*)) (outer *handling*))
    (setf (cdr handling) outer)
    (loop
      (handler-case
          (return (let ((*handling* (or (car handling) outer)))
                    (funcall (py-generator-step g) sent thrown)))
        ;; Nothing has reset the location since the error, so translating
        ;; after unwinding still reports the failing statement.
        (error (c)
          (let ((k (car handler)) (c (translate-condition c)))
            (unless k (resignal c))
            (setf (car exception) (delivered (raised-exception c))
                  (car state) k (car *location*) caller sent nil thrown nil)))))))

(defun enter-handler (handling e)
  "Make E the exception being handled. Return the one it replaces."
  (prog1 (car handling) (setf (car handling) e *handling* e)))

(defun leave-handler (handling prior)
  (setf (car handling) prior *handling* (or prior (cdr handling)))
  nil)

(defun finish-with-error (g c)
  (setf (py-generator-state g) :done)
  (let ((e (raised-exception c)))
    ;; PEP 479: StopIteration escaping a generator body.
    (if (instancep e (builtin-type "StopIteration"))
        (let ((r (make-exception "RuntimeError" "generator raised StopIteration")))
          (setf (py-exception-cause r) e (py-exception-suppress-context r) t)
          (raise r))
        (resignal c))))

(defun run-step (g sent thrown)
  ;; A cleanup is much cheaper than a handler on every resumption. If the
  ;; body exits abnormally the generator is finished, and a StopIteration
  ;; leaving it is replaced by RuntimeError for its receiver (PEP 479).
  (setf (py-generator-state g) :running)
  (let ((r +unbound+))
    (unwind-protect
         (setf r (let ((control (py-generator-control g)))
                   (if (and control (svref control 1))
                       (guarded-step g sent thrown control)
                       (funcall (py-generator-step g) sent thrown))))
      (if (eq r +unbound+)
          (progn (setf (py-generator-state g) :done) (mark-escaped))
          (setf (py-generator-state g) (if (return-signal-p r) :done :suspended))))
    r))

(defun mark-escaped ()
  (let* ((c *in-flight*) (e (and c (raised-exception c))))
    (when (and (py-exception-p e) (stop-iteration-p e))
      (let ((r (make-exception "RuntimeError" "generator raised StopIteration")))
        (setf (py-exception-cause r) e (py-exception-suppress-context r) t
              (py-exception-location r) (py-exception-location e)
              (py-exception-escaped e) r)))))

(defun fast-next (g)
  "The next value of a state machine, or +STOP+ when it finishes."
  (case (py-generator-state g)
    (:done +stop+)
    (:running (py-error "ValueError" "generator already executing"))
    (t (let ((r (run-step g nil nil)))
         (if (return-signal-p r) +stop+ r)))))

(defun resume-fast (g kind value)
  (ecase (py-generator-state g)
    (:running (py-error "ValueError" "generator already executing"))
    (:done (case kind
             (:throw (signal-exception value))
             (:close nil)
             (t (raise (make-exception "StopIteration")))))
    ((:created :suspended)
     (case kind
       (:close (if (and (py-generator-control g) (eq (py-generator-state g) :suspended))
                   (close-suspended g)
                   (progn (setf (py-generator-state g) :done) nil)))
       (:throw
        (if (eq (py-generator-state g) :created)
            (progn (setf (py-generator-state g) :done) (signal-exception value))
            (run-step g nil value)))
       (t
        (when (and (eq kind :send) value (eq (py-generator-state g) :created))
          (type-fail "can't send non-None value to a just-started generator"))
        (let ((r (run-step g (if (eq kind :send) value nil) nil)))
          (if (return-signal-p r)
              (let ((e (make-exception "StopIteration")))
                (when (return-signal-value r)
                  (setf (py-exception-args e) (vector (return-signal-value r))))
                (raise e))
              r)))))))

(defun close-suspended (g)
  ;; Raise GeneratorExit at the suspension point so finally, with and
  ;; yield from delegates can clean up.
  (let ((r (handler-case (run-step g nil (make-exception "GeneratorExit"))
             (py-raised (c)
               (let ((e (raised-exception c)))
                 (if (or (instancep e (builtin-type "GeneratorExit")) (stop-iteration-p e))
                     (return-from close-suspended nil)
                     (resignal c)))))))
    (if (return-signal-p r)
        (return-signal-value r)
        (py-error "RuntimeError" "generator ignored GeneratorExit"))))

(defun delegate-step (iterator sent thrown first)
  "One step of yield from: a value to yield, or a RETURN-SIGNAL holding
the delegate's return value."
  (handler-case
      (cond ((or first (and (null sent) (null thrown)))
             (if (py-generator-p iterator)
                 (resume-generator iterator :next nil)
                 (let ((v (py-next iterator))) (if (eq v +stop+) (return-signal nil) v))))
            ((and thrown (instancep thrown (builtin-type "GeneratorExit")))
             ;; PEP 380: close the delegate, then raise in the delegator.
             (if (py-generator-p iterator)
                 (resume-generator iterator :close nil)
                 (when (special-method iterator "close") (call-attribute iterator "close")))
             (raise-in-generator thrown))
            (thrown
             (if (or (py-generator-p iterator) (special-method iterator "throw"))
                 (if (py-generator-p iterator) (resume-generator iterator :throw thrown)
                     (call-attribute iterator "throw" thrown))
                 (raise-in-generator thrown)))
            ((py-generator-p iterator) (resume-generator iterator :send sent))
            (t (call-attribute iterator "send" sent)))
    (py-raised (c)
      (let ((e (raised-exception c)))
        (if (stop-iteration-p e)
            (return-signal (let ((a (py-exception-args e))) (and (plusp (length a)) (svref a 0))))
            (resignal c))))))

(defun resume-generator (g kind value)
  "Resume G with KIND :NEXT, :SEND, :THROW or :CLOSE. Return the next
yielded value, or raise StopIteration or the generator's exception."
  (when (py-generator-step g) (return-from resume-generator (resume-fast g kind value)))
  (ecase (py-generator-state g)
    (:running (py-error "ValueError" "generator already executing"))
    (:done
     (case kind
       (:throw (signal-exception value))
       (:close (return-from resume-generator nil))
       (t (raise (make-exception "StopIteration")))))
    (:created
     (case kind
       (:send (when value (type-fail "can't send non-None value to a just-started generator")))
       (:close (setf (py-generator-state g) :done) (return-from resume-generator nil)))
     (start-generator-thread g))
    (:suspended))
  (setf (py-generator-state g) :running
        (py-generator-mailbox g) (cons kind value))
  (egcl-thread:signal-semaphore (py-generator-resume g))
  (egcl-thread:wait-on-semaphore (py-generator-reply g))
  (destructuring-bind (reply . payload) (py-generator-mailbox g)
    (ecase reply
      (:yield
       (setf (py-generator-state g) :suspended)
       (when (eq kind :close)
         (py-error "RuntimeError" "generator ignored GeneratorExit"))
       payload)
      (:return
       (setf (py-generator-state g) :done)
       (unless (eq kind :close)
         (let ((e (make-exception "StopIteration")))
           (when payload (setf (py-exception-args e) (vector payload)))
           (raise e))))
      (:error
       (setf (py-generator-state g) :done)
       (let ((e (raised-exception payload)))
         (cond ((and (eq kind :close) (instancep e (builtin-type "GeneratorExit"))) nil)
               ;; PEP 479: StopIteration escaping a generator body.
               ((instancep e (builtin-type "StopIteration"))
                (let ((r (make-exception "RuntimeError" "generator raised StopIteration")))
                  (setf (py-exception-cause r) e (py-exception-suppress-context r) t)
                  (raise r)))
               (t (resignal payload))))))))

(defun generator-yield (value)
  "Suspend the running generator, returning the value sent on resumption."
  (let ((g *generator*))
    (unless g (py-error "RuntimeError" "yield outside a running generator"))
    (setf (py-generator-mailbox g) (cons :yield value))
    (egcl-thread:signal-semaphore (py-generator-reply g))
    (egcl-thread:wait-on-semaphore (py-generator-resume g))
    (destructuring-bind (kind . sent) (py-generator-mailbox g)
      (ecase kind
        (:next nil)
        (:send sent)
        (:throw (raise-in-generator sent))
        (:close (raise (make-exception "GeneratorExit")))))))

(defun raise-in-generator (exception)
  (let ((e (as-exception exception)))
    (setf (py-exception-location e) nil)
    (raise e)))

(defun yield-from (iterable)
  "Delegate to a subiterator (PEP 380) and return its return value."
  (let ((it (py-iter iterable)))
    (if (py-generator-p it)
        ;; Forward send, throw and close to the delegate.
        (let ((sent nil) (kind :next))
          (loop
            (let ((value (handler-case (resume-generator it kind sent)
                           (py-raised (c)
                             (let ((e (raised-exception c)))
                               (if (stop-iteration-p e)
                                   (return (let ((a (py-exception-args e))) (and (plusp (length a)) (svref a 0))))
                                   (resignal c)))))))
              (handler-case (setf sent (generator-yield value) kind (if sent :send :next))
                (py-raised (c)
                  (let ((e (raised-exception c)))
                    (if (instancep e (builtin-type "GeneratorExit"))
                        (progn (resume-generator it :close nil) (resignal c))
                        (setf kind :throw sent e))))))))
        (loop for value = (py-next it)
              until (eq value +stop+)
              do (generator-yield value)
              finally (return nil)))))

(defun generator-methods ()
  (define-methods "generator"
    ("__iter__" (self) self)
    ("__next__" (self) (resume-generator self :next nil))
    ("send" (self value) (resume-generator self :send value))
    ("throw" (self exception &rest ignored)
     (declare (ignore ignored))
     (resume-generator self :throw (as-exception exception)))
    ("close" (self) (resume-generator self :close nil) nil))
  (setf (gethash "__name__" (py-type-dict (builtin-type "generator")))
        (py-property #'py-generator-name)))
