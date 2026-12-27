;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with backtraces.expected.
;;;
;;; PRINT-THREAD-BACKTRACE interrupts a thread to record the frames it
;;; was running, then prints them in the requesting thread.

(defpackage :backtrace-tests (:use :cl))
(in-package :backtrace-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defvar *done* nil)
(defun inner-spin () (loop until *done*) :spun)
(defun middle-fn () (list (inner-spin)))
(defun outer-fn () (car (middle-fn)))

;; Which of NAMES appear in TEXT, in order. The thread may be stopped
;; deep in library code, below the frames named here.
(defun frame-names (text names)
  (let ((start 0))
    (loop for name in names
          for at = (search name text :start2 start)
          collect (and at (progn (setf start at) name)))))

(check "other" (let ((th (egcl-thread:make-thread #'outer-fn :name "spinner")))
                 (sleep 0.05)
                 (let ((text (with-output-to-string (s) (egcl-thread:print-thread-backtrace th :stream s :count 50))))
                   (setf *done* t)
                   (list (frame-names text '("Thread spinner" "INNER-SPIN" "MIDDLE-FN" "OUTER-FN"))
                         (egcl-thread:join-thread th)))))
(check "count" (let ((th (egcl-thread:make-thread (lambda () (let ((*done* nil)) (outer-fn))))))
                 (sleep 0.05)
                 (let ((text (with-output-to-string (s) (egcl-thread:print-thread-backtrace th :stream s :count 1))))
                   (egcl-thread:interrupt-thread th (lambda () (setf *done* t)))
                   (egcl-thread:join-thread th)
                   ;; The heading and one frame, wherever the thread was.
                   (count #\Newline text))))
(defun self-b () (with-output-to-string (s) (egcl-thread:print-thread-backtrace (egcl-thread:current-thread) :stream s)))
;; By default a tail call to a global function replaces its caller.
(defun self-a () (declare (optimize (debug 2))) (self-b))
(check "self" (frame-names (self-a) '("SELF-B" "SELF-A")))

;; A second interrupt cannot run until the first returns. Walk the
;; interrupted execution directly, including the original T1 callers.
(check "interrupt"
       (let* ((result nil)
              (worker (egcl-thread:make-thread
                       (lambda () (let ((*done* nil)) (outer-fn))))))
         (sleep 0.05)
         (egcl-thread:interrupt-thread
          worker
          (lambda ()
            (unwind-protect
                 (let ((text (with-output-to-string (out)
                               (egcl-thread:print-thread-backtrace
                                (egcl-thread:current-thread) :stream out :timeout 1))))
                   (setf result (frame-names text '("INNER-SPIN" "MIDDLE-FN" "OUTER-FN"))))
              (setf *done* t))))
         (list (egcl-thread:join-thread worker :default :failed) result)))
