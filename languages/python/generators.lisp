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
  (let ((g (%make-py-generator :name name :code code :arguments arguments :kind "generator")))
    (setf (py-iterator-next g)
          (lambda () (handler-case (resume-generator g :next nil)
                       (py-raised (c)
                         (if (instancep (raised-exception c) (builtin-type "StopIteration")) +stop+
                             (error c))))))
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
                             (:throw (error 'py-raised :exception (cdr first)))
                             (:close (error 'py-raised :exception (make-exception "GeneratorExit"))))
                           (cons :return (apply (py-generator-code g) (py-generator-arguments g)))))
                     (py-raised (c) (cons :error c))
                     (error (c) (cons :error (translate-condition c))))))
           (egcl-thread:signal-semaphore (py-generator-reply g))
           nil)
         :name (format nil "generator ~A" (py-generator-name g)))))

(defun resume-generator (g kind value)
  "Resume G with KIND :NEXT, :SEND, :THROW or :CLOSE. Return the next
yielded value, or raise StopIteration or the generator's exception."
  (ecase (py-generator-state g)
    (:running (py-error "ValueError" "generator already executing"))
    (:done
     (case kind
       (:throw (error 'py-raised :exception value))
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
               (t (error payload))))))))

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
                               (if (instancep e (builtin-type "StopIteration"))
                                   (return (let ((a (py-exception-args e))) (and (plusp (length a)) (svref a 0))))
                                   (error c)))))))
              (handler-case (setf sent (generator-yield value) kind (if sent :send :next))
                (py-raised (c)
                  (let ((e (raised-exception c)))
                    (if (instancep e (builtin-type "GeneratorExit"))
                        (progn (resume-generator it :close nil) (error c))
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
