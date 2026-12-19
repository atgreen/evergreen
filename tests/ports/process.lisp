;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-EXT:LAUNCH-PROGRAM and the PROCESS-* functions (lisp/process.lisp)
;;; that UIOP's LAUNCH-PROGRAM uses. tests/ports/run.sh runs it and
;;; expects PROCESS-PASS. tests/library/launch-program.lisp compares the
;;; UIOP layer with SBCL.

(defpackage :process-test (:use :cl))
(in-package :process-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e) (princ-to-string e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(check "pipes and wait"
       (let ((p (egcl-ext:launch-program '("sh" "-c" "read x; echo \"[$x]\"; exit 5")
                                         :input :stream :output :stream)))
         (write-line "λ input" (egcl-ext:process-input p))
         (finish-output (egcl-ext:process-input p))
         (list (read-line (egcl-ext:process-output p))
               (egcl-ext:process-wait p)
               (multiple-value-list (egcl-ext:process-status p))
               (egcl-ext:process-exit-code p)
               (egcl-ext:process-alive-p p)
               (egcl-ext:process-close p)))
       '("[λ input]" 5 (:exited 5) 5 nil t))
(check "wait option"
       (egcl-ext:process-exit-code (egcl-ext:launch-program "exit 2" :wait t))
       2)
(check "running, then killed"
       (let ((p (egcl-ext:launch-program '("sleep" "30"))))
         (list (egcl-ext:process-exit-code p) (egcl-ext:process-status p)
               (egcl-ext:process-alive-p p) (egcl-ext:process-kill p 9)
               (multiple-value-list (egcl-ext:process-wait p))
               (multiple-value-list (egcl-ext:process-status p))))
       '(nil :running t t (137 9) (:signaled 9)))
(check "environment replaces, directory applies"
       (let ((p (egcl-ext:launch-program "echo \"$A-$HOME\"; pwd" :output :stream
                                         :environment '("A=1") :directory "/")))
         (prog1 (list (read-line (egcl-ext:process-output p)) (read-line (egcl-ext:process-output p)))
           (egcl-ext:process-wait p)))
       '("1-" "/"))
(check "error output shares output"
       (let ((p (egcl-ext:launch-program '("sh" "-c" "echo a; echo b >&2") :output :stream
                                         :error-output :output)))
         (prog1 (list (read-line (egcl-ext:process-output p)) (read-line (egcl-ext:process-output p))
                      (egcl-ext:process-error-output p))
           (egcl-ext:process-wait p)))
       '("a" "b" nil))
(check "missing program"
       (handler-case (egcl-ext:launch-program '("/nonexistent/egcl-child")) (file-error () :file-error))
       :file-error)
(check "bad specifier"
       (handler-case (egcl-ext:launch-program '("true") :input :output) (error () :error))
       :error)
;; With other threads running, a blocking wait runs at the thread's next
;; park and a pipe read waits there too, so collections proceed.
(check "waits while threads run"
       (let* ((stop nil)
              (worker (egcl-thread:make-thread
                       (lambda () (loop until stop count (make-list 100)))))
              (p (egcl-ext:launch-program '("sh" "-c" "sleep 0.2; echo late; exit 4") :output :stream)))
         (prog1 (list (read-line (egcl-ext:process-output p)) (egcl-ext:process-wait p))
           (setf stop t)
           (egcl-thread:join-thread worker)))
       '("late" 4))
(check "threads launch together"
       (let ((threads (loop for i below 4
                            collect (let ((i i))
                                      (egcl-thread:make-thread
                                       (lambda ()
                                         (let ((p (egcl-ext:launch-program (list "sh" "-c" (format nil "echo ~D" i))
                                                                           :output :stream)))
                                           (prog1 (read-line (egcl-ext:process-output p))
                                             (egcl-ext:process-wait p)))))))))
         (mapcar #'egcl-thread:join-thread threads))
       '("0" "1" "2" "3"))

(format t "~:[PROCESS-FAIL ~D~;PROCESS-PASS~]~%" (zerop *failures*) *failures*)
