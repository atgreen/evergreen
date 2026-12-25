;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-EXT:LAUNCH-PROGRAM, the PROCESS-* functions and UIOP:RUN-PROGRAM
;;; on Windows: tests/ports/process.lisp with cmd.exe in place of sh.
;;; The Windows workflow runs it and expects WINDOWS-PROCESS-PASS.

(defpackage :windows-process-test (:use :cl))
(in-package :windows-process-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e) (princ-to-string e))))))
     (unless (equalp actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defun line (stream)
  "A line from STREAM without the CR that Windows programs end it with."
  (string-right-trim '(#\Return) (read-line stream)))

(check "pipes and wait"
       ;; CALL expands %x% after SET /P has read it.
       (let ((p (egcl-ext:launch-program "set /p x=& call echo [%x%]& exit /b 5"
                                         :input :stream :output :stream)))
         (write-line "some input" (egcl-ext:process-input p))
         (finish-output (egcl-ext:process-input p))
         (list (line (egcl-ext:process-output p))
               (egcl-ext:process-wait p)
               (multiple-value-list (egcl-ext:process-status p))
               (egcl-ext:process-exit-code p)
               (egcl-ext:process-alive-p p)
               (egcl-ext:process-close p)))
       '("[some input]" 5 (:exited 5) 5 nil t))
(check "wait option"
       (egcl-ext:process-exit-code (egcl-ext:launch-program "exit 2" :wait t))
       2)
(check "running, then killed"
       ;; SET /P waits for a line that never comes.
       (let ((p (egcl-ext:launch-program "set /p x=" :input :stream)))
         (list (egcl-ext:process-exit-code p) (egcl-ext:process-status p)
               (egcl-ext:process-alive-p p) (egcl-ext:process-kill p 9)
               (multiple-value-list (egcl-ext:process-wait p))
               (multiple-value-list (egcl-ext:process-status p))
               (egcl-ext:process-close p)))
       '(nil :running t t (137 9) (:signaled 9) t))
(check "environment replaces, directory applies"
       (let ((p (egcl-ext:launch-program "echo %A%-%PATH%& cd" :output :stream
                                         :environment '("A=1") :directory "C:/")))
         (prog1 (list (line (egcl-ext:process-output p)) (line (egcl-ext:process-output p)))
           (egcl-ext:process-wait p)))
       ;; cmd leaves an unset variable as written.
       '("1-%PATH%" "C:\\"))
(check "error output shares output"
       (let ((p (egcl-ext:launch-program "echo a& 1>&2 echo b" :output :stream :error-output :output)))
         (prog1 (list (line (egcl-ext:process-output p)) (line (egcl-ext:process-output p))
                      (egcl-ext:process-error-output p))
           (egcl-ext:process-wait p)))
       '("a" "b" nil))
(check "the shell gets the command as typed"
       (let ((p (egcl-ext:launch-program "echo \"a  b\" ^& c" :output :stream)))
         (prog1 (line (egcl-ext:process-output p)) (egcl-ext:process-wait p)))
       "\"a  b\" & c")
(check "a list runs the program itself"
       (let ((p (egcl-ext:launch-program '("cmd.exe" "/c" "exit 7"))))
         (egcl-ext:process-wait p))
       7)
(check "missing program"
       (handler-case (egcl-ext:launch-program '("C:/nonexistent/egcl-child")) (file-error () :file-error))
       :file-error)
(check "bad specifier"
       (handler-case (egcl-ext:launch-program '("cmd.exe") :input :output) (error () :error))
       :error)
;; With other threads running, a blocking wait runs at the thread's next
;; park and a pipe read waits there too, so collections proceed.
(check "waits while threads run"
       (let* ((stop nil)
              (worker (egcl-thread:make-thread
                       (lambda () (loop until stop count (make-list 100)))))
              (p (egcl-ext:launch-program "echo late& exit /b 4" :output :stream)))
         (prog1 (list (line (egcl-ext:process-output p)) (egcl-ext:process-wait p))
           (setf stop t)
           (egcl-thread:join-thread worker)))
       '("late" 4))
(check "threads launch together"
       (let ((threads (loop for i below 4
                            collect (let ((i i))
                                      (egcl-thread:make-thread
                                       (lambda ()
                                         (let ((p (egcl-ext:launch-program (format nil "echo ~D" i)
                                                                           :output :stream)))
                                           (prog1 (line (egcl-ext:process-output p))
                                             (egcl-ext:process-wait p)))))))))
         (mapcar #'egcl-thread:join-thread threads))
       '("0" "1" "2" "3"))
(check "UIOP:RUN-PROGRAM with a string and a list"
       (list (string-right-trim '(#\Return #\Newline) (uiop:run-program "echo hi" :output :string))
             (nth-value 2 (uiop:run-program '("cmd.exe" "/c" "exit 3") :ignore-error-status t)))
       '("hi" 3))

(format t "~:[WINDOWS-PROCESS-FAIL ~D~;WINDOWS-PROCESS-PASS~]~%" (zerop *failures*) *failures*)
