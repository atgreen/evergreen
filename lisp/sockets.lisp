;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; TCP sockets: the EGCL::%SOCKET-* primitives of Evergreen c0926876
;;; (docs/egcl-lisp-api.md), which the pinned usocket backend
;;; (backend/egcl.lisp) uses, with EGCL-EXT:IO-TIMEOUT and
;;; EGCL-EXT:SOCKET-OS-ERROR. A listener is an integer handle and a
;;; connection a bidirectional (UNSIGNED-BYTE 8) Gray stream. Everything
;;; reaches the runtime through EGCL-PRIM:SOCKET-OPERATION, whose
;;; operation codes are documented in runtime/src/code/sockets.rs.
;;; These are adapter interfaces, not a portable sockets API.

(defpackage :egcl-internal
  (:use :common-lisp)
  (:export #:%expand-type-spec))

(defpackage :egcl-sockets
  (:use :common-lisp :egcl-gray-streams)
  (:export #:io-timeout #:socket-os-error #:socket-os-error-errno #:socket-stream
           #:%socket-connect #:%socket-listen #:%socket-accept #:%socket-close
           #:%socket-listener-ready-p #:%socket-local-port #:%socket-listener-local-name
           #:%socket-local-name #:%socket-peer-name #:%socket-read-timeout
           #:%socket-wait-for-input #:%socket-fd))

(in-package :egcl-internal)

;;; Element types arrive as written by the caller, for example
;;; FLEXI-STREAMS:OCTET. Name the two a socket understands canonically
;;; and return any other specifier unchanged.
(defun %expand-type-spec (spec)
  (flet ((same (canonical)
           (and (subtypep spec canonical) (subtypep canonical spec))))
    (cond ((same '(unsigned-byte 8)) '(unsigned-byte 8))
          ((same 'character) 'character)
          (t spec))))

(in-package :egcl-sockets)

(define-condition io-timeout (stream-error simple-condition) ())

(define-condition socket-os-error (file-error simple-condition)
  ((errno :initarg :errno :initform nil :reader socket-os-error-errno))
  (:report (lambda (condition stream)
             (apply #'format stream (simple-condition-format-control condition)
                    (simple-condition-format-arguments condition)))))

;; Kept in step with UNRESOLVED and TIMED-OUT in sockets.rs.
(defconstant +unresolved+ -65536)
(defconstant +timed-out+ -65537)

(defun socket-failure (code operation &optional stream)
  "Signal the condition for the negative runtime result CODE."
  (cond ((and stream (= code +timed-out+))
         (error 'io-timeout :stream stream
                :format-control "Socket ~A timed out"
                :format-arguments (list operation)))
        ((= code +timed-out+)
         (error 'socket-os-error :pathname nil :errno nil
                :format-control "Socket ~A timed out" :format-arguments (list operation)))
        ((= code +unresolved+)
         (error 'socket-os-error :pathname nil :errno nil
                :format-control "Socket ~A failed: host not found"
                :format-arguments (list operation)))
        (t
         (error 'socket-os-error :pathname nil :errno (- code)
                :format-control "Socket ~A failed: ~A"
                :format-arguments (list operation
                                        (egcl-prim:socket-operation 10 (- code)))))))

(defun %socket-wait (handle timeout-ms)
  ;; Wait until HANDLE is readable. While other threads run, a wait that
  ;; can block is deferred to this thread's next park, so collections
  ;; need not wait for it: the runtime answers -65538, the thread yields
  ;; and asks again for the result.
  (loop
    (let ((result (egcl-prim:socket-operation 7 handle timeout-ms)))
      (unless (eql result -65538) (return result))
      (egcl-thread:thread-yield))))

(defun checked (result operation &optional stream)
  (if (and (integerp result) (minusp result))
      (socket-failure result operation stream)
      result))

(defun timeout-ms (value)
  (check-type value (or null (integer 1 *)))
  value)

;;; Streams

(defconstant +buffer-size+ 8192)

(defun make-octets (n) (make-array n :element-type '(unsigned-byte 8)))

(defclass socket-stream (fundamental-binary-input-stream fundamental-binary-output-stream)
  ((handle :initarg :handle :reader socket-handle)
   (input :initform (make-octets +buffer-size+))
   (input-start :initform 0)
   (input-end :initform 0)
   (eof :initform nil)
   (output :initform (make-octets +buffer-size+))
   (output-end :initform 0)))

(defun live-handle (stream)
  (unless (slot-value stream 'egcl-gray-streams::open-p)
    (error 'stream-error :stream stream))
  (socket-handle stream))

;;; Refill an empty input buffer. False at end of file.
(defun fill-input (stream)
  (with-slots (input input-start input-end eof) stream
    (cond ((< input-start input-end) t)
          (eof nil)
          (t (%socket-wait (live-handle stream) -2)
             (let ((end (checked (egcl-prim:socket-operation
                                  4 (live-handle stream) input 0 +buffer-size+)
                                 "read" stream)))
               (setf input-start 0 input-end end)
               (if (zerop end) (progn (setf eof t) nil) t))))))

(defun flush-output (stream)
  (with-slots (output output-end) stream
    (when (plusp output-end)
      (let ((end output-end))
        (setf output-end 0)
        (checked (egcl-prim:socket-operation 5 (live-handle stream) output 0 end)
                 "write" stream)))
    nil))

(defmethod stream-read-byte ((stream socket-stream))
  (if (fill-input stream)
      (with-slots (input input-start) stream
        (prog1 (aref input input-start) (incf input-start)))
      :eof))

(defmethod stream-read-sequence ((stream socket-stream) sequence start end)
  (let ((index start) (end (or end (length sequence))))
    (with-slots (input input-start input-end) stream
      (loop while (and (< index end) (fill-input stream))
            do (let ((n (min (- end index) (- input-end input-start))))
                 (replace sequence input :start1 index :start2 input-start
                                         :end2 (+ input-start n))
                 (incf index n)
                 (incf input-start n))))
    index))

;;; True when a byte can be read without blocking, false at end of file.
;;; A ready descriptor is read into the buffer, so nothing is lost.
(defmethod stream-listen ((stream socket-stream))
  (with-slots (input-start input-end eof) stream
    (cond ((< input-start input-end) t)
          (eof nil)
          ((egcl-prim:socket-operation 7 (live-handle stream) 0) (fill-input stream))
          (t nil))))

(defmethod stream-clear-input ((stream socket-stream))
  (with-slots (input-start input-end) stream
    (setf input-start 0 input-end 0))
  nil)

(defmethod stream-write-byte ((stream socket-stream) integer)
  (check-type integer (unsigned-byte 8))
  (with-slots (output output-end) stream
    (when (= output-end +buffer-size+) (flush-output stream))
    (setf (aref output output-end) integer)
    (incf output-end))
  integer)

(defmethod stream-write-sequence ((stream socket-stream) sequence start end)
  (let ((index start) (end (or end (length sequence))))
    (with-slots (output output-end) stream
      (loop while (< index end)
            do (when (= output-end +buffer-size+) (flush-output stream))
               (let ((n (min (- end index) (- +buffer-size+ output-end))))
                 (replace output sequence :start1 output-end :start2 index :end2 (+ index n))
                 (incf output-end n)
                 (incf index n)))))
  sequence)

(defmethod stream-force-output ((stream socket-stream)) (flush-output stream))
(defmethod stream-finish-output ((stream socket-stream)) (flush-output stream))
(defmethod stream-clear-output ((stream socket-stream))
  (setf (slot-value stream 'output-end) 0)
  nil)

;;; CLOSE becomes generic at start-up (see gray-streams.lisp), so its
;;; method is installed the same way, when the first socket stream opens.
(defvar *close-installed* nil)
(defvar *close-lock* (egcl-thread:make-mutex :name "Socket CLOSE method"))
(push (lambda () (setf *close-installed* nil)) egcl-ext:*init-hooks*)

(defun close-socket (stream abort)
  (when (slot-value stream 'egcl-gray-streams::open-p)
    (unwind-protect (unless abort (flush-output stream))
      (setf (slot-value stream 'egcl-gray-streams::open-p) nil)
      (egcl-prim:socket-operation 3 (socket-handle stream))))
  t)

(defun open-socket-stream (handle)
  ;; Install once even when several threads open sockets together; a
  ;; thread that skips this must not use CLOSE before the method exists.
  (unless *close-installed*
    (egcl-thread:with-mutex (*close-lock*)
      (unless *close-installed*
        (eval '(defmethod close ((stream socket-stream) &key abort)
                (close-socket stream abort)))
        (setf *close-installed* t))))
  (make-instance 'socket-stream :handle handle))

(defun endpoint (handle operation)
  (let* ((octets (make-octets 16))
         (code (checked (egcl-prim:socket-operation operation handle octets)
                        "address query")))
    (list (subseq octets 0 (mod code 32)) (floor code 32))))

;;; The primitives

(defun %socket-connect (host port &optional timeout-ms)
  "A connected (UNSIGNED-BYTE 8) stream to HOST and PORT."
  (check-type host string)
  (check-type port (integer 1 65535))
  (open-socket-stream (checked (egcl-prim:socket-operation 0 host port (timeout-ms timeout-ms))
                          "connect")))

(defun %socket-listen (&optional (host "127.0.0.1") (port 0) (backlog 5)
                                       (reuse-address t))
  "A listener handle bound to HOST and PORT; port 0 picks a free one."
  (check-type host string)
  (check-type port (integer 0 65535))
  (check-type backlog (integer 0 2147483647))
  (checked (egcl-prim:socket-operation 1 host port backlog (and reuse-address t)) "listen"))

(defun %socket-accept (listener)
  "Wait for a connection on LISTENER and return its stream."
  (check-type listener integer)
  (%socket-wait listener -2)
  (open-socket-stream (checked (egcl-prim:socket-operation 2 listener) "accept")))

(defun %socket-close (listener)
  "Close a listener handle, waking a pending accept. A stream closes with CLOSE."
  (if (typep listener 'socket-stream)
      (close listener)
      (when (integerp listener) (egcl-prim:socket-operation 3 listener)))
  nil)

(defun %socket-listener-ready-p (listener &optional (timeout-ms 0))
  "Whether LISTENER has a pending connection within TIMEOUT-MS (negative waits)."
  (check-type listener integer)
  (check-type timeout-ms integer)
  (and (checked (%socket-wait listener (max timeout-ms -1)) "listener wait") t))

(defun %socket-local-port (listener)
  (when (integerp listener)
    (let ((name (%socket-listener-local-name listener)))
      (and name (second name)))))

(defun %socket-listener-local-name (listener)
  "(OCTETS PORT) for LISTENER, or NIL once it is closed."
  (check-type listener integer)
  (let* ((octets (make-octets 16))
         (code (egcl-prim:socket-operation 8 listener octets)))
    (unless (minusp code)
      (list (subseq octets 0 (mod code 32)) (floor code 32)))))

(defun %socket-local-name (stream)
  (check-type stream socket-stream)
  (endpoint (live-handle stream) 8))

(defun %socket-peer-name (stream)
  (check-type stream socket-stream)
  (endpoint (live-handle stream) 9))

(defun %socket-read-timeout (stream &optional (timeout-ms nil timeout-p))
  "The receive timeout of STREAM in milliseconds, or NIL; with TIMEOUT-MS, set it first."
  (check-type stream socket-stream)
  (checked (if timeout-p
               (egcl-prim:socket-operation 6 (live-handle stream) (or (timeout-ms timeout-ms) 0))
               (egcl-prim:socket-operation 6 (live-handle stream)))
           "timeout"))

(defun %socket-wait-for-input (stream &optional timeout-ms)
  "Whether STREAM has input, or is at end of file, within TIMEOUT-MS.
NIL or a negative timeout waits indefinitely and zero polls."
  (check-type stream socket-stream)
  (check-type timeout-ms (or null integer))
  (with-slots (input-start input-end eof) stream
    (or (< input-start input-end) eof
        (and (checked (%socket-wait (live-handle stream)
                                    (if (and timeout-ms (>= timeout-ms 0)) timeout-ms -1))
                      "wait")
             t))))

(defun %socket-fd (stream)
  "The descriptor of STREAM, or NIL."
  (when (typep stream 'socket-stream)
    (egcl-prim:socket-operation 11 (socket-handle stream))))


;;; The compiler gives functions named in EGCL and EGCL-EXT fixed library
;;; entries, so these names live here and are imported where Evergreen
;;; spells them: EGCL::%SOCKET-* and the EGCL-EXT conditions.
(import '(%socket-connect %socket-listen %socket-accept %socket-close
          %socket-listener-ready-p %socket-local-port %socket-listener-local-name
          %socket-local-name %socket-peer-name %socket-read-timeout
          %socket-wait-for-input %socket-fd)
        :egcl)
(import '(io-timeout socket-os-error socket-os-error-errno) :egcl-ext)
(export '(io-timeout socket-os-error socket-os-error-errno) :egcl-ext)

(in-package :cl-user)
