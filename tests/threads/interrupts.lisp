;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with interrupts.expected.
;;;
;;; INTERRUPT-THREAD runs a function nested below the interrupted code at
;;; its next poll. The suspended frames must stay intact across collections
;;; inside the interrupt, and no transfer may leave the interrupt into them.

(defpackage :interrupt-tests (:use :cl))
(in-package :interrupt-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defvar *self* (egcl-thread:current-thread))
(defvar *ran* 0)
(defvar *special* :outer)

;; Wait, without allocating, until the interrupt has run. The live
;; structure in this frame must survive whatever the interrupt does.
(defun interrupted (fn)
  (let ((cell (list 42 (list 1 2) (make-string 3 :initial-element #\z))) (done nil))
    (egcl-thread:interrupt-thread *self* (lambda () (unwind-protect (funcall fn) (setf done t))))
    (loop until done)
    cell))

(check "basic" (list (interrupted (lambda () (incf *ran*))) *ran*))
;; A full collection inside the interrupt moves the suspended frame's objects.
(check "gc" (interrupted (lambda ()
                           (let ((l nil)) (dotimes (i 200000) (push (list i) l)) (egcl-ext:gc :full t) (length l)))))
;; A THROW leaves the interrupt for the interrupted code's CATCH.
(check "throw" (list (catch 'outer (interrupted (lambda () (throw 'outer :escaped)))) :resumed))
(check "throw-values" (multiple-value-list (catch 'outer (interrupted (lambda () (throw 'outer (values 1 2 3)))))))
(check "return-from" (block outer (interrupted (lambda () (return-from outer :left)))))
(check "go" (let ((n 0))
              (tagbody
               again (incf n)
                     (when (< n 3) (interrupted (lambda () (go again)))))
              n))
;; Cleanups in the interrupted frames run as the transfer passes them.
(check "outer-cleanup" (let ((cleaned 0))
                         (list (catch 'outer (unwind-protect (interrupted (lambda () (throw 'outer :escaped)))
                                               (incf cleaned)))
                               cleaned)))
(check "cleanup" (let ((cleaned 0)) (interrupted (lambda () (unwind-protect (incf *ran*) (incf cleaned)))) cleaned))
(check "special" (progn (interrupted (lambda () (let ((*special* :inner)) (setf *ran* *special*))))
                        (list *ran* *special*)))
;; An error inside the interrupt reaches a handler in the interrupted code.
(check "error" (handler-case (progn (interrupted (lambda () (error "boom"))) :resumed)
                 (error () :caught-outside)))
(check "handled-inside" (progn (interrupted (lambda () (handler-case (error "boom") (error () :ok)))) :resumed))
;; Another thread's interrupt runs in the target, in its dynamic
;; environment, and a parked target wakes to run it.
(defvar *flag* :global)
(check "cross-thread" (let ((th (egcl-thread:make-thread (lambda () (let ((*flag* nil)) (loop until *flag*) *flag*)))))
                        (sleep 0.05)
                        (egcl-thread:interrupt-thread th (lambda () (setf *flag* :interrupted)))
                        (list (egcl-thread:join-thread th) *flag*)))
(defvar *log* nil)
;; Send short bursts while the receiver alternates between draining its
;; queue and polling in Lisp. Publish readiness inside the dynamic binding.
(defvar *ready-round* 0)
(defun interrupt-bursts (rounds)
  (setq *ready-round* 0)
  (let ((deadline (+ (get-internal-real-time) (* 15 internal-time-units-per-second)))
        (th (egcl-thread:make-thread
             (lambda ()
               (let ((*log* nil))
                 (dotimes (r rounds)
                   (setq *log* nil *ready-round* (1+ r))
                   (loop until (= (length *log*) 3))
                   (unless (equal *log* '(2 1 0)) (error "Interrupt order")))
                 (reverse *log*))))))
    (dotimes (r rounds)
      (loop until (= *ready-round* (1+ r)) do
        (when (> (get-internal-real-time) deadline)
          (error "Interrupt delivery stalled before round ~D" r))
        (egcl-thread:thread-yield))
      (dotimes (i 3)
        (let ((v i)) (egcl-thread:interrupt-thread th (lambda () (push v *log*))))))
    (egcl-thread:join-thread th :timeout 15)))
(check "in-order" (interrupt-bursts 1000))
(defvar *lock* (egcl-thread:make-mutex))
(defvar *cv* (egcl-thread:make-condition-variable))
(defvar *wake* nil)
(check "parked" (let* ((ran nil)
                       (th (egcl-thread:make-thread
                            (lambda () (let ((held (list 7 8 9)))
                                         (egcl-thread:with-mutex (*lock*)
                                           (loop until *wake* do (egcl-thread:condition-wait *cv* *lock*)))
                                         held)))))
                  (sleep 0.1)
                  (egcl-thread:interrupt-thread th (lambda ()
                                                     (let ((l nil)) (dotimes (i 100000) (push (list i) l)) (egcl-ext:gc :full t))
                                                     (setf ran t)))
                  (loop until ran do (sleep 0.01))
                  (egcl-thread:with-mutex (*lock*) (setf *wake* t) (egcl-thread:condition-broadcast *cv*))
                  (list ran (egcl-thread:join-thread th))))
(check "finished" (let ((th (egcl-thread:make-thread (lambda () :done))))
                    (egcl-thread:join-thread th)
                    (handler-case (egcl-thread:interrupt-thread th (lambda ())) (error () :refused))))
;; Cancel a worker by interrupting it with a THROW to its own CATCH,
;; even while it is parked.
(check "cancel" (let ((th (egcl-thread:make-thread (lambda () (catch 'stop (loop) :never)))))
                  (sleep 0.05)
                  (egcl-thread:interrupt-thread th (lambda () (throw 'stop :cancelled)))
                  (egcl-thread:join-thread th)))
(check "cancel-parked" (let ((th (egcl-thread:make-thread (lambda () (catch 'stop (sleep 30) :slept)))))
                         (sleep 0.05)
                         (egcl-thread:interrupt-thread th (lambda () (throw 'stop :cancelled)))
                         (egcl-thread:join-thread th)))
;; A sleeping thread holds no lock: a worker allocates and collects meanwhile.
(check "sleep" (let ((th (egcl-thread:make-thread (lambda ()
                                                    (let ((l nil)) (dotimes (i 100000) (push (list i) l)))
                                                    (egcl-ext:gc :full t)
                                                    :done))))
                 (sleep 1)
                 (list (egcl-thread:thread-alive-p th) (egcl-thread:join-thread th))))
