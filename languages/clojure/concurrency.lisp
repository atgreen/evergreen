;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defstruct (atomic-ref (:constructor atomic-ref (cell))) cell)

(defun compare-and-set (ref old new)
  (let ((cell (atomic-ref-cell ref)))
    (if (eq old (egcl-ext:cas (car cell) old new)) :true :false)))

(defun swap-atom (ref fn &rest args)
  ;; Evaluate outside a lock. If a competing update won, run the function
  ;; again against the newly published value.
  (loop with cell = (atomic-ref-cell ref)
        for old = (car cell) for new = (apply (call-target fn) old args)
        when (eq old (egcl-ext:cas (car cell) old new)) return new))

(defstruct (completion (:constructor completion (future-p)))
  future-p (gate (egcl-concurrency:make-gate)) (answer (list nil)))

(defun deliver-answer (target success value)
  ;; The enclosing pair distinguishes an unresolved result from nil.
  (let ((cell (completion-answer target)))
    (when (null (egcl-ext:cas (car cell) nil (cons success value)))
      (egcl-concurrency:open-gate (completion-gate target))
      target)))

(defun submit-future (thunk)
  (let ((bindings *dynamic-bindings*) (target (completion t)))
    (egcl-thread:make-thread
     (lambda ()
       (let ((*dynamic-bindings* bindings))
         (handler-case (deliver-answer target t (funcall (call-target thunk)))
           (error (cause) (deliver-answer target nil cause))))
       nil)
     :name "egclj future")
    target))

(defun wait-result (target &optional timeout default)
  (if (egcl-concurrency:wait-on-gate (completion-gate target)
                                     :timeout (and timeout (/ timeout 1000d0)))
      (let ((answer (car (completion-answer target))))
        (if (car answer) (cdr answer)
            (error (exception-info "future failed" (map-literal) (cdr answer)))))
      default))

(defun realized-p (x)
  (cond ((completion-p x) (egcl-concurrency:gate-open-p (completion-gate x)))
        ((deferred-p x) (null (deferred-thunk x)))
        (t (error "expected a future, promise or lazy sequence"))))

(defun concurrency-procedures (bind)
  (funcall bind "atom" (lambda (x) (atomic-ref (list x))))
  (funcall bind "compare-and-set!" #'compare-and-set)
  (funcall bind "swap!" #'swap-atom)
  (funcall bind "reset!" (lambda (ref x) (setf (car (atomic-ref-cell ref)) x)))
  (funcall bind "future-call" #'submit-future)
  (funcall bind "future?" (lambda (x)
                            (if (and (completion-p x) (completion-future-p x)) :true :false)))
  (funcall bind "promise" (lambda () (completion nil)))
  (funcall bind "deliver" (lambda (p value)
                           (when (completion-future-p p) (error "cannot deliver a future"))
                           (deliver-answer p t value)))
  (funcall bind "realized?" (lambda (x) (if (realized-p x) :true :false))))
