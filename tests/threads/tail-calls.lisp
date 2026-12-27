;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with tail-calls.expected.
;;;
;;; Global functions that call each other in tail position reuse one
;;; frame. The cycle has no loop, so the calls must poll: a thread in it
;;; still stops for collections and interrupts, with its arguments intact.
;;; Only x86-64 has these jumps. Other targets skip the checks that need
;;; them and print the expected line.

(defpackage :tail-call-tests (:use :cl))
(in-package :tail-call-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defvar *done* nil)
(defun ping (n x) (if *done* (list :ping x) (pong n (list (car x) :pong))))
(defun pong (n x) (if *done* (list :pong x) (ping n (list (car x) :ping))))
;; No allocation and no special: only the calls can stop this one.
(defun idle-a (n x) (if (eql n -1) x (idle-b n x)))
(defun idle-b (n x) (if (eql n -2) x (idle-a n x)))

(defun collect () (dotimes (i 5) (make-list 20000) (egcl-ext:gc :full t)))

(defun run ()
  (setf *done* nil)
  (let* ((key (list 1 2 3))
         (worker (egcl-thread:make-thread (lambda () (ping 0 (list (list 4 5 6) :start)))))
         (idle (egcl-thread:make-thread (lambda () (catch 'stop (idle-a 0 (list 7 8 9))))))
         (deep (egcl-thread:make-thread (lambda () (catch 'stop (idle-a 0 key))))))
    (sleep 0.05)
    (collect)
    (setf *done* t)
    (egcl-thread:interrupt-thread idle (lambda () (throw 'stop :stopped)))
    (egcl-thread:interrupt-thread deep (lambda () (collect) (throw 'stop (list :collected key))))
    (list (first (second (egcl-thread:join-thread worker)))
          (egcl-thread:join-thread idle) (egcl-thread:join-thread deep))))
(check "stopped"
       #+x86-64 (run)
       #-x86-64 '((4 5 6) :stopped (:collected (1 2 3))))
(defun count-a (n x) (if (= n 0) x (count-b (- n 1) x)))
(defun count-b (n x) (if (= n 0) x (count-a (- n 1) x)))
;; The arguments of a jump are the only references to these objects.
(check "roots"
       #-x86-64 '((0 (0)) (1 (1)) (2 (2)))
       #+x86-64
       (let ((threads (loop for i below 3 collect
                        (let ((i i)) (egcl-thread:make-thread (lambda () (count-a 3000000 (list i (list i)))))))))
         (collect)
         (mapcar #'egcl-thread:join-thread threads)))

(defun frame-names (text names)
  (remove-if-not (lambda (name) (search name text)) names))
(defun trace-self ()
  (with-output-to-string (s) (egcl-thread:print-thread-backtrace (egcl-thread:current-thread) :stream s)))
(defun caller-default () (trace-self))
(defun caller-debug () (declare (optimize (debug 2))) (trace-self))
(defun caller-error (x) (error "failed ~A" x))
(check "replaced"
       #-x86-64 '("TRACE-SELF")
       #+x86-64 (frame-names (caller-default) '("TRACE-SELF" "CALLER-DEFAULT")))
(check "debug" (frame-names (caller-debug) '("TRACE-SELF" "CALLER-DEBUG")))
;; A call to a standard function keeps its caller.
(check "library"
       (block nil
         (handler-bind ((error (lambda (c) (declare (ignore c))
                                 (return (frame-names (trace-self) '("TRACE-SELF" "CALLER-ERROR"))))))
           (caller-error 1))))
