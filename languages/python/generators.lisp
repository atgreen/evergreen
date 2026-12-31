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
  (let ((g (%make-py-generator :name name :code code :arguments arguments
                               :resume (egcl-thread:make-semaphore :name "generator resume")
                               :reply (egcl-thread:make-semaphore :name "generator reply"))))
    (setf (py-generator-next g)
          (lambda () (python-handler-case (resume g :next nil)
                       (py-raised (c)
                         (if (stop-iteration-p (raised-exception c)) +stop+
                             (resignal c))))))
    (py-iterator (py-generator-next g) "generator" g)))

(defun generator-wrapper (code name &optional flavor)
  "A function that returns a new generator instead of running CODE."
  (lambda (&rest arguments) (with-flavor (make-generator code arguments name) flavor)))

(defun with-flavor (generator flavor)
  "Mark GENERATOR as the coroutine or async generator an async def makes."
  (setf (py-generator-flavor (py-iterator-generator generator)) flavor)
  generator)

(defun awaitable-iterator (x)
  "What await X delegates to: a coroutine itself, or X.__await__()."
  (let ((g (generator-of x)))
    (if (and g (py-generator-flavor g)) x
        (let ((method (special-method x "__await__")))
          (unless method (type-fail "'~A' object can't be awaited" (type-name x)))
          (call-method method x)))))

(defun start-generator-thread (g)
  (setf (py-generator-thread g)
        (egcl-thread:make-thread
         (lambda ()
           (egcl-thread:wait-on-semaphore (py-generator-resume g))
           (let ((*generator* g))
             (setf (py-generator-mailbox g)
                   (python-handler-case
                       (with-python-errors
                         (let ((first (py-generator-mailbox g)))
                           ;; Thrown in before the first next().
                           (case (car first)
                             (:throw (signal-exception (cdr first)))
                             (:close (signal-exception (make-exception "GeneratorExit"))))
                           (cons :return (apply (py-generator-code g) (py-generator-arguments g)))))
                     (py-raised (c) (delivered (raised-exception c)) (cons :error c))
                     (error (c) (cons :error (translate-condition c))))))
           (egcl-thread:signal-semaphore (py-generator-reply g))
           nil)
         :name (format nil "generator ~A" (py-generator-name g)))))

;;; State machines. The compiler proved no handler inside the body can
;;; see an exception raised at a yield, so close() simply finishes the
;;; generator and throw() raises at the suspension point.

(defun make-fast-generator (step name cell &optional control)
  ;; CELL holds the state the body dispatches on. CONTROL is present
  ;; when the body has yield from or can suspend in a try or with. It
  ;; holds that cell and, for the latter, the cells of GUARDED-STEP.
  (let ((g (%make-py-generator :name name :step step :control control :cell cell
                               :plain (and (not (and control (svref control 1))) step))))
    (py-iterator (lambda () (fast-next g)) "generator" g)))

(defun finish-generator (value)
  "The last value a state machine's code returns: +STOP+, with VALUE,
what the generator returned, left in its mailbox."
  (setf (py-generator-mailbox *running*) value)
  +stop+)

(defun guarded-step (g sent thrown control)
  ;; Deliver an exception from the body to its inline handler by
  ;; reentering at the handler's state, as often as it takes. The body
  ;; sees its own exception being handled, or else the caller's.
  (let ((state (svref control 0)) (handler (svref control 1))
        (exception (svref control 2)) (handling (svref control 3))
        (caller (car *location*)) (outer *handling*))
    (setf (cdr handling) outer)
    (loop
      ;; A catch costs an eighth of a handler. RESIGNAL throws here.
      (let* ((c (translate-condition
                 (catch g
                   (return (let ((*guard* g) (*handling* (or (car handling) outer)))
                             (funcall (py-generator-step g) sent thrown))))))
             (k (car handler))
             (e (delivered (raised-exception c))))
        (unless k (resignal c))
        (setf (car exception) e
              (car state) k (car *location*) caller sent nil thrown nil)))))

(defun enter-handler (handling e)
  "Make E the exception being handled. Return the one it replaces."
  (prog1 (car handling) (setf (car handling) e *handling* e)))

(defun leave-handler (handling prior)
  (setf (car handling) prior *handling* (or prior (cdr handling)))
  nil)

;;; A state machine's state is its cell, written by its own code: the
;;; point to resume at each yield and -1 when it returns. Nothing is
;;; written to enter or leave it. It is running while it is on the chain
;;; from *RUNNING* through each generator's resumer, and one that raises
;;; is finished by DELIVERED where the exception is caught.

(defun run-step (g sent thrown)
  (setf (py-generator-outer g) *running*)
  (let ((*running* g) (control (py-generator-control g)))
    (if (and control (svref control 1))
        (guarded-step g sent thrown control)
        (funcall (py-generator-step g) sent thrown))))

(defun running-p (g)
  (loop for x = *running* then (py-generator-outer x) while x thereis (eq x g)))

(defun live-state (g)
  (let ((k (car (py-generator-cell g))))
    (cond ((running-p g) :running)
          ((eql k -1) :done)
          ((eql k 0) :created)
          (t :suspended))))

(defun finish (g) (setf (car (py-generator-cell g)) -1))

(defun generator-next (g)
  "The next value of a generator, or +STOP+ when it finishes."
  (if (py-generator-step g) (fast-next g) (funcall (py-generator-next g))))

(defun fast-next (g)
  (ecase (live-state g)
    ((:created :suspended) (run-step g nil nil))
    (:running (py-error "ValueError" "generator already executing"))
    (:done +stop+)))

(defun resume-fast (g kind value &aux (state (live-state g)))
  (ecase state
    (:running (py-error "ValueError" "generator already executing"))
    (:done (case kind
             (:throw (signal-exception value))
             (:close nil)
             (t (raise (make-exception "StopIteration")))))
    ((:created :suspended)
     (case kind
       (:close (if (and (py-generator-control g) (eq state :suspended))
                   (close-suspended g)
                   (progn (finish g) nil)))
       (:throw
        (if (eq state :created)
            (progn (finish g) (signal-exception value))
            (run-step g nil value)))
       (t
        (when (and (eq kind :send) value (eq state :created))
          (type-fail "can't send non-None value to a just-started generator"))
        (let ((r (run-step g (if (eq kind :send) value nil) nil)))
          (if (eq r +stop+)
              (let ((e (make-exception "StopIteration")) (value (py-generator-mailbox g)))
                (when value (setf (py-exception-args e) (vector value)))
                (raise e))
              r)))))))

(defun close-suspended (g)
  ;; Raise GeneratorExit at the suspension point so finally, with and
  ;; yield from delegates can clean up.
  (let ((r (python-handler-case (run-step g nil (make-exception "GeneratorExit"))
             (py-raised (c)
               (let ((e (delivered (raised-exception c))))
                 (if (or (instancep e (builtin-type "GeneratorExit")) (stop-iteration-p e))
                     (return-from close-suspended nil)
                     (resignal c)))))))
    (if (eq r +stop+)
        (py-generator-mailbox g)
        (py-error "RuntimeError" "generator ignored GeneratorExit"))))

(defun delegate-step (iterator sent thrown first)
  "One step of yield from: a value to yield, or a RETURN-SIGNAL holding
the delegate's return value."
  (python-handler-case
      (cond ((or first (and (null sent) (null thrown)))
             (if (generator-of iterator)
                 (resume-generator iterator :next nil)
                 (let ((v (py-next iterator))) (if (eq v +stop+) (return-signal nil) v))))
            ((and thrown (instancep thrown (builtin-type "GeneratorExit")))
             ;; PEP 380: close the delegate, then raise in the delegator.
             (if (generator-of iterator)
                 (resume-generator iterator :close nil)
                 (when (special-method iterator "close") (call-attribute iterator "close")))
             (raise-in-generator thrown))
            (thrown
             (if (or (generator-of iterator) (special-method iterator "throw"))
                 (if (generator-of iterator) (resume-generator iterator :throw thrown)
                     (call-attribute iterator "throw" thrown))
                 (raise-in-generator thrown)))
            ((generator-of iterator) (resume-generator iterator :send sent))
            (t (call-attribute iterator "send" sent)))
    (py-raised (c)
      (let ((e (raised-exception c)))
        (if (stop-iteration-p e)
            (return-signal (let ((a (py-exception-args e))) (and (plusp (length a)) (svref a 0))))
            (resignal c))))))

(defun resume-generator (generator kind value)
  "Resume the Python GENERATOR with KIND :NEXT, :SEND, :THROW or :CLOSE.
Return the next yielded value, or raise StopIteration or its exception."
  (resume (py-iterator-generator generator) kind value))

(defun resume (g kind value)
  (when (py-generator-step g) (return-from resume (resume-fast g kind value)))
  (ecase (py-generator-state g)
    (:running (py-error "ValueError" "generator already executing"))
    (:done
     (case kind
       (:throw (signal-exception value))
       (:close (return-from resume nil))
       (t (raise (make-exception "StopIteration")))))
    (:created
     (case kind
       (:send (when value (type-fail "can't send non-None value to a just-started generator")))
       (:close (setf (py-generator-state g) :done) (return-from resume nil)))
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
    (if (generator-of it)
        ;; Forward send, throw and close to the delegate.
        (let ((sent nil) (kind :next))
          (loop
            (let ((value (python-handler-case (resume-generator it kind sent)
                           (py-raised (c)
                             (let ((e (raised-exception c)))
                               (if (stop-iteration-p e)
                                   (return (let ((a (py-exception-args e))) (and (plusp (length a)) (svref a 0))))
                                   (resignal c)))))))
              (python-handler-case (setf sent (generator-yield value) kind (if sent :send :next))
                (py-raised (c)
                  (let ((e (delivered (raised-exception c))))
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
  (define-methods "coroutine"
    ("__await__" (self) self)
    ("send" (self value) (resume-generator self :send value))
    ("throw" (self exception &rest ignored)
     (declare (ignore ignored))
     (resume-generator self :throw (as-exception exception)))
    ("close" (self) (resume-generator self :close nil) nil))
  (define-methods "async_generator"
    ("__aiter__" (self) self))
  (setf (gethash "__name__" (py-type-dict (builtin-type "generator")))
        (py-property (lambda (self) (py-generator-name (py-iterator-generator self))))))
