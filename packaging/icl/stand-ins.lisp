;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Small replacements for libraries that need an OS.

;;; In a web browser ICL is one Lisp image in one thread: there are no
;;; sockets, no other processes and no foreign libraries. This file defines the
;;; packages that ICL's own source names, with only what it uses, so that the
;;; source loads unchanged.
;;;
;;; The page and Lisp send each other JSON. Lisp takes the page's messages with
;;; iclReceive of worker.mjs, and writes its own to standard output, one to
;;; a line. When the page falls behind, a write there waits, so a loop that
;;; prints cannot flood the browser.

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Things EGCL has under another name
;;; ─────────────────────────────────────────────────────────────────────────────

(cl:defpackage #:icl-web
  (:use #:cl)
  (:export #:re-export #:receive #:page-idle #:*idle-hook* #:run-deferred))
(cl:in-package #:icl-web)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun re-export (from to)
    "Make the external symbols of the package FROM external in TO."
    (do-external-symbols (symbol from)
      (shadowing-import (list symbol) to)
      (export (list symbol) to))))

(defpackage #:trivial-gray-streams (:use))
(defpackage #:closer-mop (:use) (:nicknames #:c2mop) (:export #:ensure-finalized))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (re-export '#:egcl-gray-streams '#:trivial-gray-streams)
  (re-export '#:egcl-mop '#:closer-mop))

(defun c2mop:ensure-finalized (class &optional (errorp t))
  (declare (ignore errorp))
  (unless (c2mop:class-finalized-p class) (c2mop:finalize-inheritance class))
  class)

(defpackage #:flexi-streams (:use #:cl)
  (:export #:make-flexi-stream #:octets-to-string #:string-to-octets))
(defun flexi-streams:string-to-octets (string &key (external-format :utf-8))
  (egcl-ext:string-to-octets string :external-format external-format))
(defun flexi-streams:octets-to-string (octets &key (external-format :utf-8))
  (egcl-ext:octets-to-string octets :external-format external-format))
(defun flexi-streams:make-flexi-stream (stream &rest options)
  (declare (ignore stream options))
  (error "ICL in the browser reads no JSON from binary streams."))

(defpackage #:float-features (:use #:cl) (:nicknames #:org.shirakumo.float-features)
  (:export #:bits-double-float #:single-float-bits #:double-float-bits))
(defun float-bits (float precision bias)
  "The IEEE bits of the finite FLOAT, whose format has PRECISION bits after the point."
  (multiple-value-bind (digits exponent sign) (integer-decode-float float)
    (let ((biased (+ exponent precision bias))
          (hidden (ash 1 precision)))
      ;; A subnormal has an exponent field of zero.
      (cond ((zerop digits) (setf biased 0))
            ((< digits hidden)
             (setf digits (ash digits (min 0 (1- biased))) biased 0))
            ((< biased 1) (setf digits (ash digits (1- biased)) biased 0)))
      (logior (if (minusp sign) (ash 1 (if (= precision 52) 63 31)) 0)
              (ash biased precision)
              (logand digits (1- hidden))))))
(defun float-features:double-float-bits (float) (float-bits float 52 1023))
(defun float-features:single-float-bits (float) (float-bits float 23 127))
(defun float-features:bits-double-float (bits)
  (let* ((exponent (ldb (byte 11 52) bits))
         (digits (ldb (byte 52 0) bits))
         (value (if (zerop exponent)
                    (scale-float (coerce digits 'double-float) -1074)
                    (scale-float (coerce (logior digits (ash 1 52)) 'double-float)
                                 (- exponent 1075)))))
    (if (logbitp 63 bits) (- value) value)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun icl-version ()
    "The version in icl.asd. Loading that file would load a TLS library."
    (with-open-file (file (merge-pathnames "icl.asd" (uiop:ensure-directory-pathname
                                                      (uiop:getenv "ICL_SOURCE"))))
      (loop for line = (read-line file)
            for trimmed = (string-left-trim " " line)
            when (uiop:string-prefix-p ":version " trimmed)
              return (read-from-string trimmed t nil :start (length ":version "))))))

(defpackage #:version-string (:use #:cl) (:export #:define-version-parameter))
(defmacro version-string:define-version-parameter (name system)
  "Only ICL and tuition use this."
  `(defparameter ,name ,(if (eq system :icl) (icl-version) "")))

(defpackage #:termp (:use #:cl) (:export #:termp))
(defun termp:termp () t)

;;; The terminal calls are never reached: the page is the terminal.
(defpackage #:osicat-posix (:use)
  (:export #:col #:ioctl #:isatty #:kill #:oflag #:row #:sigtstp #:tcgetattr #:tcsaflush
           #:tcsanow #:tcsetattr #:termios #:tiocgwinsz #:winsize #:iflag #:cflag #:lflag #:cc))
(defpackage #:cffi (:use #:cl)
  (:export #:with-foreign-object #:foreign-slot-value #:foreign-alloc #:foreign-free #:mem-ref
           #:with-foreign-slots #:foreign-funcall #:defcfun))
(defun osicat-posix:isatty (fd) (declare (ignore fd)) 1)
(defmacro cffi:with-foreign-object (binding &body body)
  (declare (ignore binding body))
  '(error "A web browser has no terminal device."))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Messages from and to the page
;;; ─────────────────────────────────────────────────────────────────────────────

(defvar *receive* nil "iclReceive of worker.mjs. A saved image cannot keep it.")
(defvar *resource* nil "The one websocket-resource.")
(defvar *deferred* '() "Functions that ICL started as threads, oldest first.")
(defvar *idle-hook* nil "Called each time Lisp is about to wait for the page.")

(defvar *to-page* nil "The stream of messages to the page, one JSON object to a line.")
(defun post (string)
  (write-line string *to-page*)
  (finish-output *to-page*))

(defpackage #:hunchensocket (:use #:cl)
  (:export #:websocket-resource #:websocket-client #:websocket-acceptor #:clients
           #:send-text-message #:send-ping #:close-connection #:client-connected
           #:client-disconnected #:client-request #:text-message-received
           #:*websocket-dispatch-table*))
(defclass hunchensocket:websocket-resource ()
  ((clients :initform '() :accessor hunchensocket:clients)))
(defclass hunchensocket:websocket-client ()
  ((request :initform nil :reader hunchensocket:client-request)))
(defgeneric hunchensocket:client-connected (resource client)
  (:method (resource client) (declare (ignore resource client))))
(defgeneric hunchensocket:client-disconnected (resource client)
  (:method (resource client) (declare (ignore resource client))))
(defgeneric hunchensocket:text-message-received (resource client message))
(defgeneric hunchensocket:send-text-message (client message)
  (:method (client message)
    (declare (ignore client))
    (post message)))
(defun hunchensocket:send-ping (client) (declare (ignore client)))
(defun hunchensocket:close-connection (client &rest options) (declare (ignore client options)))

(defpackage #:hunchentoot (:use #:cl) (:export #:header-in #:header-in*))
(defun hunchentoot:header-in (name request) (declare (ignore name request)) nil)
(defun hunchentoot:header-in* (name &optional request) (declare (ignore name request)) nil)

(defun receive (&optional (wait t))
  "Handle one message from the page. Unless WAIT, do nothing if there is none.
   Return true if there was a message, and :END after the last one."
  (let ((message (egcl-js:js-call (or *receive*
                                      (setf *receive* (egcl-js:js-eval "iclReceive")))
                                  (if wait 1 0))))
    (cond ((string= message "") nil)
          ;; Only a test sends this.
          ((string= message "end") :end)
          (t (hunchensocket:text-message-received
              *resource* (first (hunchensocket:clients *resource*)) message)
             t))))

(defun run-deferred ()
  "Run what ICL started as threads. Return true if there was anything."
  (when *deferred*
    (loop for thread = (pop *deferred*) while thread do (run-thread thread))
    t))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Threads: a new thread runs when Lisp would next wait for the page
;;; ─────────────────────────────────────────────────────────────────────────────

(defpackage #:bt (:use #:cl) (:nicknames #:bordeaux-threads)
  (:export #:make-lock #:with-lock-held #:make-thread #:destroy-thread #:thread-alive-p
           #:make-condition-variable #:condition-notify #:condition-wait))
(defstruct thread function name)
(defun run-thread (thread)
  (let ((function (thread-function thread)))
    (setf (thread-function thread) nil)
    (when function
      (handler-case (funcall function)
        (error (error) (format *error-output* "~&; ~A: ~A~%" (thread-name thread) error))))))
(defun bt:make-lock (&optional name) name)
(defmacro bt:with-lock-held ((lock &rest options) &body body)
  (declare (ignore options))
  `(progn ,lock (locally ,@body)))
(defun bt:make-thread (function &key name &allow-other-keys)
  (let ((thread (make-thread :function function :name name)))
    (setf *deferred* (append *deferred* (list thread)))
    thread))
(defun bt:destroy-thread (thread)
  (setf (thread-function thread) nil))
(defun bt:thread-alive-p (thread) (and (thread-function thread) t))
(defun bt:make-condition-variable (&key name) name)
(defun bt:condition-notify (variable) (declare (ignore variable)))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Channels: an empty one takes messages from the page until it has an item
;;; ─────────────────────────────────────────────────────────────────────────────

(defpackage #:chanl (:use #:cl)
  (:export #:unbounded-channel #:send #:recv #:recv-blocks-p))
(defclass chanl:unbounded-channel ()
  ((items :initform '() :accessor items)
   (tail :initform nil :accessor tail)))
(defun chanl:send (channel item)
  (let ((cell (list item)))
    (if (items channel)
        (setf (cdr (tail channel)) cell)
        (setf (items channel) cell))
    (setf (tail channel) cell)
    channel))
(defun chanl:recv (channel)
  (loop
    (when (items channel) (return (pop (items channel))))
    ;; Take what has already come before doing work that can wait.
    (unless (receive nil)
      (unless (run-deferred)
        (when *idle-hook* (funcall *idle-hook*))
        (when (eq (receive) :end) (return nil))))))
(defun chanl:recv-blocks-p (channel)
  (loop until (items channel)
        while (eq (receive nil) t))
  (null (items channel)))
