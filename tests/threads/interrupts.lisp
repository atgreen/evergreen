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
;; A THROW cannot leave the interrupt; the interrupted code resumes.
(check "throw" (list (catch 'outer (interrupted (lambda () (throw 'outer :escaped)))) :resumed))
(check "cleanup" (let ((cleaned 0)) (interrupted (lambda () (unwind-protect (incf *ran*) (incf cleaned)))) cleaned))
(check "special" (progn (interrupted (lambda () (let ((*special* :inner)) (setf *ran* *special*))))
                        (list *ran* *special*)))
;; An error handled outside cannot reach its handler through the
;; interrupt either. For now it is dropped there (eg2-ynwn.19.3).
(check "error" (handler-case (progn (interrupted (lambda () (error "boom"))) :resumed)
                 (error () :caught-outside)))
(check "handled-inside" (progn (interrupted (lambda () (handler-case (error "boom") (error () :ok)))) :resumed))
(check "other-thread" (egcl-thread:join-thread
                       (egcl-thread:make-thread
                        (lambda () (handler-case (egcl-thread:interrupt-thread *self* (lambda ()))
                                     (error () :refused))))))
