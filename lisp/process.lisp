;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Child processes: EGCL-EXT:LAUNCH-PROGRAM and the PROCESS-* functions,
;;; which UIOP's LAUNCH-PROGRAM and WAIT-PROCESS use (docs/developer/extensions.md).
;;; The runtime starts the child and owns its pipes
;;; (runtime/src/code/process.rs, EGCL-PRIM:FOREIGN-OPERATION 24). A pipe
;;; is a handle in the socket table, so a process stream is a socket
;;; stream that also reads and writes UTF-8 characters.

(defpackage :egcl-process
  (:use :common-lisp :egcl-gray-streams)
  (:export #:launch-program #:process #:process-p #:process-pid
           #:process-input #:process-output #:process-error-output
           #:process-wait #:process-exit-code #:process-status #:process-alive-p
           #:process-kill #:process-close #:process-stream #:launch-error))

(in-package :egcl-process)

;;; Streams

;;; A bivalent stream over a pipe: octets through the socket stream's
;;; methods, characters encoded as UTF-8 in the same buffers. A malformed
;;; sequence reads as U+FFFD.
(defclass process-stream (egcl-sockets:socket-stream
                          fundamental-character-input-stream
                          fundamental-character-output-stream)
  ((unread :initform nil)
   (column :initform 0)))

(defmethod gray-stream-element-type ((stream process-stream)) 'character)

(defun next-octet (stream)
  (if (egcl-sockets::fill-input stream)
      (with-slots (egcl-sockets::input egcl-sockets::input-start) stream
        (prog1 (aref egcl-sockets::input egcl-sockets::input-start)
          (incf egcl-sockets::input-start)))
      nil))

(defun peek-octet (stream)
  (and (egcl-sockets::fill-input stream)
       (with-slots (egcl-sockets::input egcl-sockets::input-start) stream
         (aref egcl-sockets::input egcl-sockets::input-start))))

(defmethod stream-read-char ((stream process-stream))
  (with-slots (unread) stream
    (when unread
      (return-from stream-read-char (prog1 unread (setf unread nil)))))
  (let ((lead (next-octet stream)))
    (cond ((null lead) :eof)
          ((< lead #x80) (code-char lead))
          (t (let ((count (cond ((= (logand lead #xe0) #xc0) 1)
                                ((= (logand lead #xf0) #xe0) 2)
                                ((= (logand lead #xf8) #xf0) 3)
                                (t 0)))
                   (code (logand lead (if (= (logand lead #xe0) #xc0) #x1f
                                          (if (= (logand lead #xf0) #xe0) #x0f #x07)))))
               (dotimes (i count)
                 (let ((next (peek-octet stream)))
                   (unless (and next (= (logand next #xc0) #x80))
                     (return-from stream-read-char (code-char #xfffd)))
                   (next-octet stream)
                   (setf code (logior (ash code 6) (logand next #x3f)))))
               (if (or (zerop count) (> code #x10ffff) (<= #xd800 code #xdfff))
                   (code-char #xfffd)
                   (code-char code)))))))

(defmethod stream-unread-char ((stream process-stream) character)
  (setf (slot-value stream 'unread) character)
  nil)

(defmethod stream-read-char-no-hang ((stream process-stream))
  (if (or (slot-value stream 'unread) (stream-listen stream))
      (stream-read-char stream)
      (and (slot-value stream 'egcl-sockets::eof) :eof)))

(defmethod stream-listen ((stream process-stream))
  (or (and (slot-value stream 'unread) t) (call-next-method)))

(defmethod stream-clear-input ((stream process-stream))
  (setf (slot-value stream 'unread) nil)
  (call-next-method))

(defmethod stream-read-sequence ((stream process-stream) sequence start end)
  (if (stringp sequence)
      (let ((end (or end (length sequence))) (index start))
        (loop while (< index end)
              do (let ((c (stream-read-char stream)))
                   (when (eq c :eof) (return))
                   (setf (char sequence index) c)
                   (incf index)))
        index)
      (call-next-method)))

(defmethod stream-write-char ((stream process-stream) character)
  (let ((code (char-code character)))
    (flet ((put (octet) (stream-write-byte stream octet)))
      (cond ((< code #x80) (put code))
            ((< code #x800)
             (put (logior #xc0 (ash code -6))) (put (logior #x80 (logand code #x3f))))
            ((< code #x10000)
             (put (logior #xe0 (ash code -12))) (put (logior #x80 (logand (ash code -6) #x3f)))
             (put (logior #x80 (logand code #x3f))))
            (t (put (logior #xf0 (ash code -18))) (put (logior #x80 (logand (ash code -12) #x3f)))
               (put (logior #x80 (logand (ash code -6) #x3f))) (put (logior #x80 (logand code #x3f))))))
    (setf (slot-value stream 'column)
          (if (eql character #\Newline) 0 (1+ (slot-value stream 'column)))))
  character)

(defmethod stream-line-column ((stream process-stream)) (slot-value stream 'column))

(defmethod stream-write-sequence ((stream process-stream) sequence start end)
  (if (stringp sequence)
      (stream-write-string stream sequence start end)
      (call-next-method)))

;;; Processes

(define-condition launch-error (file-error simple-condition) ()
  (:report (lambda (condition stream)
             (apply #'format stream (simple-condition-format-control condition)
                    (simple-condition-format-arguments condition)))))

;;; CODE is NIL while the process may run, else the exit code, or
;;; +SIGNALED+ plus the signal that ended it. Windows exit codes use all
;;; 32 bits, so the signals start above them.
(defconstant +signaled+ (expt 2 32))
(defstruct (process (:constructor %make-process (pid input output error-output))
                    (:copier nil))
  pid input output error-output code)

(defmethod print-object ((process process) stream)
  (print-unreadable-object (process stream :type t)
    (format stream "~D ~(~A~)" (process-pid process) (process-status process))))

(defun %stdio (spec direction)
  (case spec
    ((nil) 0)
    ((t :inherit :interactive) 1)
    (:stream 2)
    (:output (if (eq direction :error-output) 3
                 (error "~S is not a valid ~S for LAUNCH-PROGRAM" spec direction)))
    (t (if (or (stringp spec) (pathnamep spec))
           (namestring (merge-pathnames spec))
           (error "~S is not a valid ~S for LAUNCH-PROGRAM: use NIL, T, :STREAM, ~
                   a pathname~:[~; or :OUTPUT~]" spec direction (eq direction :error-output))))))

(defun %strings (list what)
  (unless (and (listp list) (list-length list) (every #'stringp list))
    (error 'type-error :datum list :expected-type 'list))
  (when (and (eq what :command) (null list))
    (error "Expected a command string or a nonempty list of strings"))
  (coerce list 'simple-vector))

(defun launch-program (command &key input output error-output environment directory wait)
  "Start COMMAND, a list of a program and its arguments or a string for
the shell (/bin/sh -c, or cmd.exe /c on Windows), and return a PROCESS without waiting for it unless WAIT is
true. INPUT, OUTPUT and ERROR-OUTPUT are each NIL for the null device,
T or :INHERIT for this process's own descriptor, :STREAM for a pipe
that PROCESS-INPUT, PROCESS-OUTPUT or PROCESS-ERROR-OUTPUT returns as a
bivalent UTF-8 stream, or a pathname, read for INPUT and appended to
otherwise. ERROR-OUTPUT may be :OUTPUT to share OUTPUT. ENVIRONMENT is a
list of \"NAME=VALUE\" strings that replaces the inherited one, and
DIRECTORY the child's working directory. A program name without a slash
is searched for in PATH."
  (let* ((argv (if (stringp command) command (%strings command :command)))
         (program (if (stringp command) #+windows "cmd.exe" #-windows "/bin/sh" (svref argv 0)))
         (codes (list (%stdio input :input) (%stdio output :output)
                      (%stdio error-output :error-output)))
         (env (and environment (%strings environment :environment)))
         (dir (and directory (namestring (merge-pathnames directory)))))
    (when (member 1 codes)
      (finish-output *standard-output*)
      (finish-output *error-output*))
    (let ((result (egcl-prim:foreign-operation 24 0 argv (first codes) (second codes)
                                               (third codes) env dir)))
      (when (integerp result)
        (error 'launch-error :pathname program
               :format-control "Cannot run ~A: ~A"
               :format-arguments (list program (egcl-prim:socket-operation 10 (- result)))))
      (flet ((open-stream (handle)
               (and handle (egcl-sockets::open-socket-stream handle 'process-stream))))
        (let ((process (%make-process (svref result 0) (open-stream (svref result 1))
                                      (open-stream (svref result 2)) (open-stream (svref result 3)))))
          (when wait (process-wait process))
          process)))))

;;; Wait for PID by parking on its pidfd (foreign operation 24, call 3)
;;; until it ends, so a fiber's carrier runs other fibers meanwhile and a
;;; thread holds no lock. Answer the status, or NIL when the caller cannot
;;; park or the target has no pidfd; the caller then waits as before.
(defun %parked-status (pid)
  (or (egcl-prim:foreign-operation 24 1 pid nil)
      (let ((handle (egcl-prim:foreign-operation 24 3 pid)))
        (unless (minusp handle)
          (unwind-protect
               (loop
                 (let ((status (egcl-prim:foreign-operation 24 1 pid nil)))
                   (when status (return status)))
                 (when (eq (egcl-sockets::%park-on handle 0 nil) :blocking)
                   (return nil)))
            (egcl-prim:socket-operation 3 handle))))))

(defun %status (process hang)
  (or (process-code process)
      (let ((status (or (and hang (%parked-status (process-pid process)))
                        (loop
                          (let ((r (egcl-prim:foreign-operation 24 1 (process-pid process) hang)))
                            ;; While other threads run, a blocking wait runs at
                            ;; this thread's next park and answers -65538.
                            (unless (eql r -65538) (return r))
                            (egcl-thread:thread-yield))))))
        (when (and status (minusp status))
          (error "Cannot wait for process ~D: ~A" (process-pid process)
                 (egcl-prim:socket-operation 10 (- status))))
        (setf (process-code process) status))))

(defun %exit-values (status)
  (if (< status +signaled+) status (values (+ 128 (- status +signaled+)) (- status +signaled+))))

(defun process-wait (process)
  "Wait for PROCESS to end. Return its exit code, or 128 plus the signal
that ended it and that signal as a second value."
  (%exit-values (%status process t)))

(defun process-exit-code (process)
  "As PROCESS-WAIT, but NIL at once while PROCESS is running."
  (let ((status (%status process nil)))
    (and status (%exit-values status))))

(defun process-status (process)
  "One of :RUNNING, :EXITED with the exit code, or :SIGNALED with the signal."
  (let ((status (%status process nil)))
    (cond ((null status) :running)
          ((< status +signaled+) (values :exited status))
          (t (values :signaled (- status +signaled+))))))

(defun process-alive-p (process)
  (eq (process-status process) :running))

(defun process-kill (process &optional (signal 15))
  "Send SIGNAL, by default SIGTERM, to PROCESS unless it has ended."
  (check-type signal (integer 0 64))
  (unless (process-code process)
    (let ((r (egcl-prim:foreign-operation 24 2 (process-pid process) signal)))
      (when (minusp r)
        (error "Cannot signal process ~D: ~A" (process-pid process)
               (egcl-prim:socket-operation 10 (- r))))))
  t)

(defun process-close (process)
  "Close the streams of PROCESS. Closing its input lets the child see end of file."
  (dolist (stream (list (process-input process) (process-output process)
                        (process-error-output process)))
    (when (and stream (open-stream-p stream)) (close stream)))
  t)

(import '(launch-program process process-p process-pid process-input process-output
          process-error-output process-wait process-exit-code process-status
          process-alive-p process-kill process-close)
        :egcl-ext)
(export '(launch-program process process-p process-pid process-input process-output
          process-error-output process-wait process-exit-code process-status
          process-alive-p process-kill process-close)
        :egcl-ext)

(in-package :cl-user)
