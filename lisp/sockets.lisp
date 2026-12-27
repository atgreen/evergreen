;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; TCP sockets: the EGCL::%SOCKET-* primitives of Evergreen c0926876
;;; (docs/egcl-lisp-api.md), which the pinned usocket backend
;;; (backend/egcl.lisp) uses, with EGCL-EXT:IO-TIMEOUT and
;;; EGCL-EXT:SOCKET-OS-ERROR. A listener is an integer handle and a
;;; connection a bidirectional (UNSIGNED-BYTE 8) Gray stream. Everything
;;; reaches the runtime through EGCL-PRIM:SOCKET-OPERATION, whose
;;; operation codes are documented in runtime/src/code/sockets.rs.
;;; Those primitives are adapter interfaces, not a portable sockets API.
;;;
;;; EGCL-SOCKETS adds what usocket needs beyond them (docs/developer/sockets.md):
;;; character and bivalent streams, non-blocking accept, socket options,
;;; UDP, name lookups and SOCKET-OS-ERROR-KIND.

(defpackage :egcl-internal
  (:use :common-lisp)
  (:export #:%expand-type-spec))

(defpackage :egcl-sockets
  (:use :common-lisp :egcl-gray-streams)
  (:export #:io-timeout #:socket-os-error #:socket-os-error-errno #:socket-os-error-kind
           #:socket-stream #:character-socket-stream #:datagram-socket #:datagram-socket-handle
           #:socket-connect #:socket-listen #:socket-accept #:socket-close #:socket-option
           #:socket-local-name #:socket-peer-name
           #:udp-open #:udp-bind #:udp-connect #:udp-send #:udp-receive
           #:resolve-host #:reverse-lookup
           #:%socket-connect #:%socket-listen #:%socket-accept #:%socket-close
           #:%socket-listener-ready-p #:%socket-local-port #:%socket-listener-local-name
           #:%socket-local-name #:%socket-peer-name #:%socket-read-timeout
           #:%socket-wait-for-input #:%socket-wait-for-any #:%socket-fd))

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
  ((errno :initarg :errno :initform nil :reader socket-os-error-errno)
   (kind :initarg :kind :initform :other :reader %socket-os-error-kind))
  (:report (lambda (condition stream)
             (apply #'format stream (simple-condition-format-control condition)
                    (simple-condition-format-arguments condition)))))

(defun socket-os-error-kind (condition)
  "The portable keyword for the failure CONDITION describes, such as
:CONNECTION-REFUSED, :ADDRESS-IN-USE, :TIMEOUT or :HOST-NOT-FOUND, or
NIL for a condition that is not a socket failure."
  (typecase condition
    (io-timeout :timeout)
    (socket-os-error (%socket-os-error-kind condition))
    (t nil)))

;; Indexed by runtime operation 12 (error_kind in sockets.rs). The
;; order follows Miser's socket error kinds.
(defvar *error-kinds*
  #(:other :interrupted :bad-file-descriptor :operation-not-permitted :invalid-argument
    :out-of-memory :no-buffers :protocol-not-supported :socket-type-not-supported
    :operation-not-supported :address-in-use :address-not-available :network-down
    :network-unreachable :network-reset :connection-aborted :connection-reset
    :already-shutdown :timeout :would-block :connection-refused :host-down
    :host-unreachable :not-connected :in-progress))

;; Kept in step with UNRESOLVED, TIMED-OUT, NAME-TRY-AGAIN and
;; NAME-NO-RECOVERY in sockets.rs.
(defconstant +unresolved+ -65536)
(defconstant +timed-out+ -65537)
(defconstant +name-try-again+ -65539)
(defconstant +name-no-recovery+ -65540)
(defconstant +would-block+ -65541)
(defconstant +cannot-park+ -65542)
(defconstant +parked+ -65543)

(defun socket-failure (code operation &optional stream)
  "Signal the condition for the negative runtime result CODE."
  (flet ((fail (kind errno detail)
           (error 'socket-os-error :pathname nil :errno errno :kind kind
                  :format-control "Socket ~A failed: ~A"
                  :format-arguments (list operation detail))))
    (cond ((and stream (= code +timed-out+))
           (error 'io-timeout :stream stream
                  :format-control "Socket ~A timed out"
                  :format-arguments (list operation)))
          ((= code +timed-out+)
           (error 'socket-os-error :pathname nil :errno nil :kind :timeout
                  :format-control "Socket ~A timed out" :format-arguments (list operation)))
          ((= code +unresolved+) (fail :host-not-found nil "host not found"))
          ((= code +name-try-again+)
           (fail :try-again nil "temporary failure in name resolution"))
          ((= code +name-no-recovery+)
           (fail :no-recovery nil "non-recoverable failure in name resolution"))
          (t (fail (svref *error-kinds* (egcl-prim:socket-operation 12 (- code)))
                   (- code) (egcl-prim:socket-operation 10 (- code)))))))

;;; Parking waits (runtime operations 21-23, netpoll.rs). As in OpenJDK's
;;; NioSocketImpl, each transfer is tried without waiting, and the caller
;;; parks on the descriptor only when it would block. A fiber's carrier
;;; runs other fibers meanwhile. A thread parks holding no lock: blocking
;;; inside a socket helper would hold the heap lock every other thread
;;; needs, so a thread could wait forever for a peer that cannot run.
;;; Each helper answers :BLOCKING when the caller cannot park (a thread
;;; running alone, a pipe, a target without a poller); the caller then
;;; uses the blocking operations.

(defun %microseconds () (get-internal-real-time))

(defun %park-on (handle direction deadline)
  "Park until HANDLE is ready to read (DIRECTION 0) or write (1), DEADLINE
(in %MICROSECONDS, or NIL) passes, or the caller is cancelled or
interrupted. Answer :BLOCKING when the caller cannot park, else NIL."
  (let ((fd (egcl-prim:socket-operation
             21 handle direction (and deadline (max 0 (- deadline (%microseconds)))))))
    (cond ((eql fd +cannot-park+) :blocking)
          ((minusp fd) (checked fd "wait"))
          (t
           ;; The park happens at the poll on entry to THREAD-YIELD. Remove
           ;; the registration however the caller wakes, even by a throw
           ;; from an interrupt.
           (unwind-protect (egcl-thread:thread-yield)
             (egcl-prim:socket-operation 22 fd direction))
           (egcl-fiber:check-fiber-cancellation)
           nil))))

(defun %io-deadline (handle option)
  "The deadline of HANDLE's receive (OPTION 4) or send (5) timeout, or NIL."
  (let ((us (egcl-prim:socket-operation 18 handle option)))
    (and (integerp us) (plusp us) (+ (%microseconds) us))))

(defun %transfer (handle octets start end writep)
  "Read into (WRITEP false) or write all of OCTETS from START to END,
parking while the connection is not ready. Answer what operations 4 and
5 answer: START + count for a read (START at end of file), END for a
write, or a negative code. Answer :BLOCKING and the next start when the
caller must continue blocking."
  (let ((deadline :unset) (direction (if writep 1 0)))
    (loop
      (let ((result (egcl-prim:socket-operation 23 handle octets start end writep)))
        (cond ((eql result +cannot-park+) (return (values :blocking start)))
              ;; A pipe transfer on the blocking pool (Windows): the caller
              ;; is armed to park until it finishes, then repeats it.
              ((eql result +parked+)
               (egcl-thread:thread-yield)
               (egcl-fiber:check-fiber-cancellation))
              ((eql result +would-block+)
               (when (eq deadline :unset)
                 (setf deadline (%io-deadline handle (if writep 5 4))))
               (when (and deadline (>= (%microseconds) deadline))
                 (return +timed-out+))
               (when (eq (%park-on handle direction deadline) :blocking)
                 (return (values :blocking start))))
              ;; A partial write: send the rest.
              ((and writep (>= result 0) (< result end)) (setf start result))
              (t (return result)))))))

(defun %parked-wait (handle timeout-ms)
  "Wait, parked, until HANDLE is readable, as operation 7 does: T, NIL
after TIMEOUT-MS (-2 for the receive timeout, negative for none), or a
negative code. Answer :BLOCKING when the caller cannot park."
  (let ((deadline (cond ((eql timeout-ms -2) :unset)
                        ((minusp timeout-ms) nil)
                        (t (+ (%microseconds) (* 1000 timeout-ms))))))
    (loop
      (let ((ready (egcl-prim:socket-operation 7 handle 0)))
        (when (or ready (eql timeout-ms 0)) (return ready)))
      (when (eq deadline :unset) (setf deadline (%io-deadline handle 4)))
      (when (and deadline (>= (%microseconds) deadline)) (return nil))
      (when (eq (%park-on handle 0 deadline) :blocking) (return :blocking)))))

(defun %socket-wait (handle timeout-ms)
  ;; Wait until HANDLE is readable, parked on the poller. Otherwise (a
  ;; thread alone, a target without a poller) a wait that can block is
  ;; deferred to the thread's next park while other threads run, so
  ;; collections need not wait for it: the runtime answers -65538, the
  ;; thread yields and asks again for the result.
  (let ((parked (%parked-wait handle timeout-ms)))
    (unless (eq parked :blocking) (return-from %socket-wait parked)))
  (loop
    (let ((result (egcl-prim:socket-operation 7 handle timeout-ms)))
      (unless (eql result -65538) (return result))
      (egcl-thread:thread-yield))))

;;; Operations 1, 14, 15, 16 and 19 resolve a name inside themselves. A
;;; caller that can park gets +PARKED+ while the lookup runs on the pool,
;;; yields, and repeats the operation to collect it.
(defun %repeat-parked (function)
  "Call FUNCTION, a socket operation that may park for a name lookup,
until it answers something other than +PARKED+, and answer that."
  (unwind-protect
       (loop
         (let ((result (funcall function)))
           (unless (eql result +parked+) (return result)))
         (egcl-thread:thread-yield)
         (egcl-fiber:check-fiber-cancellation))
    (egcl-prim:socket-operation 30)))

(defmacro parked-operation (&rest arguments)
  `(%repeat-parked (lambda () (egcl-prim:socket-operation ,@arguments))))

;;; Name lookups and connects (operations 24-29). A lookup runs on the
;;; runtime's blocking pool while the caller parks; a connect is
;;; nonblocking, and the caller parks until it completes, as OpenJDK's
;;; NioSocketImpl.connect does for a virtual thread.

(defun %await-lookup (ticket)
  "Park until the lookup TICKET is done. Answer its address count, or a
negative code."
  (loop
    (let ((result (egcl-prim:socket-operation 25 ticket)))
      (when result (return result)))
    (egcl-thread:thread-yield)
    (egcl-fiber:check-fiber-cancellation)))

(defun %lookup (host port datagramp function)
  "Call FUNCTION with the lookup ticket of HOST and its address count (or a
negative code), and answer its values. Answer :BLOCKING when the caller
cannot park."
  (let ((ticket (egcl-prim:socket-operation 24 host port datagramp)))
    (if (eql ticket +cannot-park+)
        :blocking
        (unwind-protect (funcall function ticket (%await-lookup ticket))
          (egcl-prim:socket-operation 28 ticket)))))

(defun %finish-connect (handle timeout-ms)
  "Park until the connect of HANDLE completes. Answer T, or a negative code."
  (let ((deadline (and timeout-ms (+ (%microseconds) (* 1000 timeout-ms)))))
    (loop
      ;; Operation 27 answers a true value (not T itself) once connected.
      (let ((result (egcl-prim:socket-operation 27 handle)))
        (cond ((eql result +would-block+))
              ((and (integerp result) (minusp result)) (return result))
              (t (return t))))
      (when (and deadline (>= (%microseconds) deadline)) (return +timed-out+))
      ;; The last other thread can exit meanwhile: then wait in slices.
      (when (eq (%park-on handle 1 deadline) :blocking) (sleep 0.001)))))

(defun %connect (host port timeout-ms)
  "Connect to HOST and PORT, trying each address in turn with TIMEOUT-MS
for each, as operation 0 does. Answer the connection handle or a negative
code."
  (let ((result
          (%lookup host port nil
                   (lambda (ticket count)
                     (if (minusp count)
                         count
                         (let ((last +unresolved+))
                           (dotimes (i count last)
                             (let ((handle (egcl-prim:socket-operation 26 ticket i))
                                   (status nil))
                               (if (minusp handle)
                                   (setf last handle)
                                   (unwind-protect
                                        (setf status (%finish-connect handle timeout-ms))
                                     (unless (eq status t)
                                       (egcl-prim:socket-operation 3 handle))))
                               (cond ((eq status t) (return handle))
                                     (status (setf last status)))))))))))
    (if (eq result :blocking)
        (egcl-prim:socket-operation 0 host port timeout-ms)
        result)))

(defun %receive (handle octets start end)
  "Read into OCTETS from START up to END, waiting for at least one octet."
  (let ((result (%transfer handle octets start end nil)))
    (if (eq result :blocking)
        (progn (%socket-wait handle -2)
               (egcl-prim:socket-operation 4 handle octets start end))
        result)))

(defun %send (handle octets start end)
  "Write all of OCTETS from START to END."
  (multiple-value-bind (result next) (%transfer handle octets start end t)
    (if (eq result :blocking)
        (egcl-prim:socket-operation 5 handle octets next end)
        result)))

(defun %accept (listener waitp)
  "The handle of the next connection on LISTENER, NIL when WAITP is false
and none is pending, or a negative code."
  (loop
    (let ((handle (egcl-prim:socket-operation 2 listener nil)))
      (cond ((or handle (not waitp)) (return handle))
            ;; Another waiter can take the connection between readiness
            ;; and the accept, so a blocking caller also asks without
            ;; waiting and loops.
            ((eq (%park-on listener 0 nil) :blocking)
             (%socket-wait listener -2))))))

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
          (t (let ((end (checked (%receive (live-handle stream) input 0 +buffer-size+)
                                 "read" stream)))
               (setf input-start 0 input-end end)
               (if (zerop end) (progn (setf eof t) nil) t))))))

(defun flush-output (stream)
  (with-slots (output output-end) stream
    (when (plusp output-end)
      (let ((end output-end))
        (setf output-end 0)
        (checked (%send (live-handle stream) output 0 end) "write" stream)))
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

(defun open-socket-stream (handle &optional (class 'socket-stream))
  ;; Install once even when several threads open sockets together; a
  ;; thread that skips this must not use CLOSE before the method exists.
  (unless *close-installed*
    (egcl-thread:with-mutex (*close-lock*)
      (unless *close-installed*
        (eval '(defmethod close ((stream socket-stream) &key abort)
                (close-socket stream abort)))
        (setf *close-installed* t))))
  (make-instance class :handle handle))

;;; Character streams are bivalent: bytes and UTF-8 characters share the
;;; buffers, so READ-BYTE and READ-CHAR may alternate. Decoding follows
;;; EGCL-EXT:OCTETS-TO-STRING: a malformed sequence reads as U+FFFD and
;;; its first offending byte starts the next character.
(defclass character-socket-stream (socket-stream fundamental-character-input-stream
                                   fundamental-character-output-stream)
  ((unread :initform nil)
   ;; Where the last character began in the input buffer, or NIL when
   ;; it straddled a refill; UNREAD-CHAR steps back to it.
   (char-start :initform nil)
   (column :initform 0)))

(defmethod egcl-gray-streams::gray-stream-element-type ((stream character-socket-stream))
  'character)

(defun read-utf-8 (stream)
  (with-slots (input input-start input-end unread char-start) stream
    (when unread
      (setf char-start nil)
      (return-from read-utf-8 (shiftf unread nil)))
    (unless (fill-input stream)
      (return-from read-utf-8 :eof))
    (let* ((start input-start)
           (lead (aref input start))
           (count (cond ((< lead 128) 0) ((<= 194 lead 223) 1) ((<= 224 lead 239) 2)
                        ((<= 240 lead 244) 3) (t -1)))
           (code (case count (0 lead) (1 (logand lead 31))
                       (2 (logand lead 15)) (3 (logand lead 7)) (t #xfffd))))
      (incf input-start)
      (dotimes (j count)
        (let ((b (and (or (< input-start input-end)
                          (progn (setf start nil) (fill-input stream)))
                      (aref input input-start))))
          (unless (and b (<= 128 b 191)
                       (or (plusp j)
                           (case lead (224 (>= b 160)) (237 (< b 160))
                                 (240 (>= b 144)) (244 (< b 144)) (t t))))
            (setq code #xfffd)
            (return))
          (setq code (+ (ash code 6) (- b 128)))
          (incf input-start)))
      (setf char-start start)
      (code-char code))))

(defmethod stream-read-char ((stream character-socket-stream))
  (read-utf-8 stream))

(defmethod stream-unread-char ((stream character-socket-stream) character)
  (with-slots (input-start unread char-start) stream
    (if char-start
        (setf input-start char-start char-start nil)
        (setf unread character)))
  nil)

(defmethod stream-listen ((stream character-socket-stream))
  (or (and (slot-value stream 'unread) t) (call-next-method)))

(defmethod stream-read-char-no-hang ((stream character-socket-stream))
  (cond ((stream-listen stream) (read-utf-8 stream))
        ((slot-value stream 'eof) :eof)
        (t nil)))

(defmethod stream-read-line ((stream character-socket-stream))
  (let ((line (make-array 80 :element-type 'character :adjustable t :fill-pointer 0)))
    (loop
      (let ((c (read-utf-8 stream)))
        (cond ((eq c :eof) (return (values (coerce line 'simple-string) t)))
              ((eql c #\Newline) (return (values (coerce line 'simple-string) nil)))
              (t (vector-push-extend c line)))))))

(defmethod stream-read-sequence ((stream character-socket-stream) sequence start end)
  (if (stringp sequence)
      (let ((end (or end (length sequence))))
        (do ((index start (1+ index)))
            ((>= index end) index)
          (let ((c (read-utf-8 stream)))
            (when (eq c :eof) (return index))
            (setf (char sequence index) c))))
      (call-next-method)))

(defmethod stream-clear-input ((stream character-socket-stream))
  (setf (slot-value stream 'unread) nil (slot-value stream 'char-start) nil)
  (call-next-method))

(defun write-utf-8 (stream character)
  (with-slots (output output-end) stream
    (flet ((put (byte)
             (when (= output-end +buffer-size+) (flush-output stream))
             (setf (aref output output-end) byte)
             (incf output-end)))
      (let ((n (char-code character)))
        (cond ((< n 128) (put n))
              ((< n 2048) (put (+ 192 (ash n -6))))
              ((< n 65536) (put (+ 224 (ash n -12))))
              (t (put (+ 240 (ash n -18))) (put (+ 128 (ldb (byte 6 12) n)))))
        (when (>= n 2048) (put (+ 128 (ldb (byte 6 6) n))))
        (when (>= n 128) (put (+ 128 (logand n 63))))))))

(defmethod stream-write-char ((stream character-socket-stream) character)
  (write-utf-8 stream character)
  (with-slots (column) stream
    (setf column (if (char= character #\Newline) 0 (1+ column))))
  character)

(defmethod stream-write-string ((stream character-socket-stream) string &optional (start 0) end)
  (let* ((end (or end (length string)))
         (newline (position #\Newline string :start start :end end :from-end t)))
    (loop for i from start below end do (write-utf-8 stream (char string i)))
    (with-slots (column) stream
      (setf column (if newline (- end newline 1) (+ column (- end start))))))
  string)

(defmethod stream-write-sequence ((stream character-socket-stream) sequence start end)
  (if (stringp sequence)
      (stream-write-string stream sequence start end)
      (call-next-method))
  sequence)

(defmethod stream-line-column ((stream character-socket-stream))
  (slot-value stream 'column))

(defun stream-class (element-type)
  "The socket stream class for ELEMENT-TYPE."
  (let ((type (egcl-internal:%expand-type-spec element-type)))
    (cond ((equal type '(unsigned-byte 8)) 'socket-stream)
          ((or (eq element-type :default) (subtypep type 'character)) 'character-socket-stream)
          (t (error 'type-error :datum element-type
                                :expected-type '(or (member character :default) (unsigned-byte 8)))))))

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
  (open-socket-stream (checked (%connect host port (timeout-ms timeout-ms)) "connect")))

(defun %socket-listen (&optional (host "127.0.0.1") (port 0) (backlog 5)
                                       (reuse-address t))
  "A listener handle bound to HOST and PORT; port 0 picks a free one."
  (check-type host string)
  (check-type port (integer 0 65535))
  (check-type backlog (integer 0 2147483647))
  (checked (parked-operation 1 host port backlog (and reuse-address t)) "listen"))

(defun %socket-accept (listener)
  "Wait for a connection on LISTENER and return its stream."
  (check-type listener integer)
  (open-socket-stream (checked (%accept listener t) "accept")))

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

(defun %ready-now-p (socket)
  "Whether a read or accept on SOCKET, a socket stream or a listener
handle, would answer at once: buffered input, end of file, a closed
socket or a readable descriptor."
  ;; Operation 7 answers a true value when readable, NIL when not, and a
  ;; negative code for a closed or failed socket, which also reads at once.
  (if (integerp socket)
      (and (egcl-prim:socket-operation 7 socket 0) t)
      (with-slots (input-start input-end eof) socket
        (or (< input-start input-end) eof
            (not (slot-value socket 'egcl-gray-streams::open-p))
            (and (egcl-prim:socket-operation 7 (socket-handle socket) 0) t)))))

(defun %socket-wait-for-any (sockets &optional timeout-ms)
  "The SOCKETS (socket streams or listener handles) that can be read or
accepted from at once, waiting until at least one can or TIMEOUT-MS
passes. NIL or a negative timeout waits indefinitely and zero polls.
The caller parks once on all of them, so a fiber's carrier runs other
fibers meanwhile; a thread running alone polls them in turn."
  (let ((deadline (and timeout-ms (> timeout-ms 0)
                       (+ (%microseconds) (* 1000 timeout-ms)))))
    (loop
      (let ((ready (remove-if-not #'%ready-now-p sockets)))
        (when (or ready (null sockets) (eql timeout-ms 0)) (return ready)))
      (when (and deadline (>= (%microseconds) deadline)) (return nil))
      (let ((handles (mapcar (lambda (s) (if (integerp s) s (socket-handle s))) sockets))
            (fds nil)
            (parked nil))
        (unwind-protect
             ;; Register all but the first without arming the park: any call
             ;; after arming can be the poll that parks. Then arm with the
             ;; first, the last step before yielding. An event on one
             ;; registered earlier leaves a mark that arming sees.
             (let ((cannot nil))
               (dolist (handle (rest handles))
                 (let ((fd (egcl-prim:socket-operation 32 handle 0)))
                   (cond ((eql fd +cannot-park+) (setf cannot t) (return))
                         ((not (minusp fd)) (push fd fds)))))
               (unless cannot
                 (let ((first (egcl-prim:socket-operation
                               21 (first handles) 0
                               (and deadline (max 0 (- deadline (%microseconds)))))))
                   (unless (minusp first)
                     (push first fds)
                     (setf parked t)
                     (egcl-thread:thread-yield)))))
          (dolist (fd fds) (egcl-prim:socket-operation 22 fd 0)))
        (if parked
            (egcl-fiber:check-fiber-cancellation)
            ;; Cannot park: poll each in turn with a short wait.
            (dolist (handle handles)
              (when (%socket-wait handle 2) (return))))))))

(defun %socket-fd (stream)
  "The descriptor of STREAM, or NIL."
  (when (typep stream 'socket-stream)
    (egcl-prim:socket-operation 11 (socket-handle stream))))

;;; EGCL-SOCKETS: the interface beyond Evergreen's primitives. A
;;; listener is still an integer handle, so the primitives and these
;;; functions mix freely. Timeouts are in seconds here.

;; A class rather than a structure, so TYPEP knows it at run time.
(defclass datagram-socket ()
  ((handle :initarg :handle :reader datagram-socket-handle)
   (ipv6 :initarg :ipv6 :reader datagram-socket-ipv6))
  (:documentation "A UDP socket from UDP-OPEN."))

(defun make-datagram-socket (handle ipv6)
  (make-instance 'datagram-socket :handle handle :ipv6 ipv6))

(defun handle-of (socket)
  (etypecase socket
    (socket-stream (live-handle socket))
    (datagram-socket (datagram-socket-handle socket))
    (integer socket)))

(defun milliseconds (seconds)
  (when seconds
    (check-type seconds (real (0) *))
    (max 1 (ceiling (* seconds 1000)))))

(defun host-string (host)
  "HOST as a name or numeric address string. HOST is a string or an
octet vector of 4 (IPv4) or 16 (IPv6) elements."
  (cond ((stringp host) host)
        ((and (vectorp host) (= (length host) 4))
         (format nil "~{~D~^.~}" (coerce host 'list)))
        ((and (vectorp host) (= (length host) 16))
         (format nil "~{~(~X~)~^:~}"
                 (loop for i from 0 below 16 by 2
                       collect (+ (* 256 (aref host i)) (aref host (1+ i))))))
        (t (error 'type-error :datum host :expected-type '(or string vector)))))

(defun simple-octets (octets)
  (if (typep octets '(simple-array (unsigned-byte 8) (*)))
      octets
      (coerce octets '(simple-array (unsigned-byte 8) (*)))))

(defun socket-connect (host port &key timeout (element-type '(unsigned-byte 8))
                                      (nodelay nil nodelay-p))
  "A stream connected to HOST and PORT. ELEMENT-TYPE (UNSIGNED-BYTE 8)
gives an octet stream; CHARACTER or :DEFAULT a bivalent UTF-8 stream.
TIMEOUT bounds the connect in seconds; NODELAY sets TCP_NODELAY."
  (let ((class (stream-class element-type))
        (handle (checked (%connect (host-string host) port (milliseconds timeout))
                         "connect"))
        (stream nil))
    (unwind-protect
         (progn
           (when nodelay-p
             (checked (egcl-prim:socket-operation 18 handle 0 (and nodelay t)) "option"))
           (setf stream (open-socket-stream handle class)))
      (unless stream (egcl-prim:socket-operation 3 handle)))))

(defun socket-listen (host port &key (backlog 5) (reuse-address t) (ipv6-only nil ipv6-only-p))
  "A listener handle bound to HOST and PORT; port 0 picks a free one.
IPV6-ONLY sets IPV6_V6ONLY before an IPv6 listener binds."
  (check-type port (integer 0 65535))
  (check-type backlog (integer 0 2147483647))
  (let ((host (host-string host)) (reuse (and reuse-address t)))
    (checked (if ipv6-only-p
                 (parked-operation 1 host port backlog reuse (and ipv6-only t))
                 (parked-operation 1 host port backlog reuse))
             "listen")))

(defun socket-accept (listener &key (wait t) (element-type '(unsigned-byte 8)))
  "The next connection on LISTENER as a stream of ELEMENT-TYPE. With WAIT
NIL, answer NIL at once when no connection is pending."
  (check-type listener integer)
  (let ((class (stream-class element-type)))
    (let ((handle (checked (%accept listener wait) "accept")))
      (and handle (open-socket-stream handle class)))))

(defun socket-close (socket)
  "Close a stream, a listener handle or a datagram socket."
  (etypecase socket
    (stream (close socket))
    (datagram-socket (egcl-prim:socket-operation 3 (datagram-socket-handle socket)))
    (integer (egcl-prim:socket-operation 3 socket)))
  nil)

(defun socket-local-name (socket)
  "The local address of SOCKET as two values: an octet vector and a port."
  (values-list (endpoint (handle-of socket) 8)))

(defun socket-peer-name (socket)
  "The peer address of a connected SOCKET as two values: an octet vector and a port."
  (values-list (endpoint (handle-of socket) 9)))

;;; Option codes of runtime operation 18. Timeouts are in seconds, NIL
;;; for none; buffer sizes in bytes; the rest are flags.
(defvar *socket-options*
  #(:tcp-nodelay :keepalive :reuse-address :broadcast :receive-timeout :send-timeout
    :receive-buffer :send-buffer :ipv6-only))

(defun option-code (option)
  (or (position (if (eq option :nodelay) :tcp-nodelay option) *socket-options*)
      (error 'type-error :datum option
                         :expected-type (cons 'member (coerce *socket-options* 'list)))))

(defun socket-option (socket option)
  "The value of OPTION on SOCKET, a stream, listener handle or datagram socket.
OPTION is :TCP-NODELAY, :KEEPALIVE, :REUSE-ADDRESS, :BROADCAST,
:RECEIVE-TIMEOUT, :SEND-TIMEOUT, :RECEIVE-BUFFER, :SEND-BUFFER or :IPV6-ONLY."
  (let* ((code (option-code option))
         (value (checked (egcl-prim:socket-operation 18 (handle-of socket) code) "option")))
    (case code
      ((4 5) (and value (/ value 1000000)))
      ((6 7) value)
      ;; The runtime answers a true flag as 1.
      (t (eql value 1)))))

(defun (setf socket-option) (value socket option)
  (let ((code (option-code option)))
    (checked (egcl-prim:socket-operation
              18 (handle-of socket) code
              (case code
                ((4 5) (when value
                         (check-type value (real 0 *))
                         (and (plusp value) (max 1 (ceiling (* value 1000000))))))
                ((6 7) (check-type value (integer 1 2147483647)) value)
                (t (and value t))))
             "option")
    value))

;;; UDP

(defun udp-open (&key host port local-host local-port family (ipv6-only nil ipv6-only-p))
  "A UDP socket. FAMILY is :IPV4 or :IPV6, by default that of HOST or
LOCAL-HOST, else :IPV4. LOCAL-HOST or LOCAL-PORT binds it; HOST and PORT
connect it. IPV6-ONLY sets IPV6_V6ONLY first."
  (check-type family (member nil :ipv4 :ipv6))
  (let* ((family (or family
                     (let ((addresses (and (or host local-host)
                                           (resolve-host (or host local-host)))))
                       (if (and addresses (notany (lambda (a) (= (length a) 4)) addresses))
                           :ipv6
                           :ipv4))))
         (ipv6 (eq family :ipv6))
         (socket (make-datagram-socket
                  (checked (egcl-prim:socket-operation 13 ipv6) "open") ipv6))
         (done nil))
    (unwind-protect
         (progn
           (when ipv6-only-p (setf (socket-option socket :ipv6-only) ipv6-only))
           (when (or local-host local-port)
             (udp-bind socket (or local-host (if ipv6 "::" "0.0.0.0")) (or local-port 0)))
           (when host (udp-connect socket host port))
           (setf done socket))
      (unless done (socket-close socket)))))

(defun udp-bind (socket host port)
  "Bind SOCKET to the local HOST and PORT, then return it."
  (check-type socket datagram-socket)
  (check-type port (integer 0 65535))
  (checked (parked-operation 14 (datagram-socket-handle socket) (host-string host) port)
           "bind")
  socket)

(defun udp-connect (socket host port)
  "Connect SOCKET to HOST and PORT, then return it. A connected socket
sends there by default and receives only from there."
  (check-type socket datagram-socket)
  (check-type port (integer 0 65535))
  (checked (parked-operation 15 (datagram-socket-handle socket) (host-string host) port)
           "connect")
  socket)

(defun udp-send (socket octets &key (start 0) end host port)
  "Send OCTETS from START to END as one datagram to HOST and PORT, or to
the connected peer when HOST is NIL. Return the count sent."
  (check-type socket datagram-socket)
  (let* ((end (or end (length octets)))
         (simple (simple-octets octets)))
    (check-type start (integer 0))
    (assert (<= start end (length octets)) (start end))
    (when host (check-type port (integer 1 65535)))
    (checked (parked-operation 16 (datagram-socket-handle socket) simple start end
                                         (and host (host-string host)) port)
             "send")))

(defun udp-receive (socket octets &key (start 0) end)
  "Receive one datagram into OCTETS from START to END; the rest of a
longer one is lost. Return the count, the sender's address octets and
the sender's port. A receive timeout signals a SOCKET-OS-ERROR whose
kind is :TIMEOUT."
  (check-type socket datagram-socket)
  (let* ((end (or end (length octets)))
         (handle (datagram-socket-handle socket))
         (simple (typep octets '(simple-array (unsigned-byte 8) (*))))
         (buffer (if simple octets (make-octets (- end start))))
         (from (make-octets 19)))
    (check-type start (integer 0))
    (assert (<= start end (length octets)) (start end))
    (checked (%socket-wait handle -2) "receive")
    (let ((count (- (checked (egcl-prim:socket-operation 17 handle buffer
                                                         (if simple start 0)
                                                         (if simple end (- end start))
                                                         from)
                             "receive")
                    (if simple start 0))))
      (unless simple (replace octets buffer :start1 start :end2 count))
      (values count (subseq from 0 (aref from 18)) (+ (* 256 (aref from 16)) (aref from 17))))))

;;; Names

(defun resolve-host (host)
  "The addresses of HOST, a name or numeric address string, as a list of
octet vectors (4 elements for IPv4, 16 for IPv6), in resolver order."
  (if (vectorp host)
      (if (stringp host)
          (let* ((records (make-octets (* 17 32)))
                 (parked (%lookup host 0 nil
                                  (lambda (ticket count)
                                    (if (minusp count)
                                        count
                                        (egcl-prim:socket-operation 29 ticket records)))))
                 (count (checked (if (eq parked :blocking)
                                     (egcl-prim:socket-operation 20 host records)
                                     parked)
                                 "lookup")))
            (loop for i from 0 below count
                  for at = (* 17 i)
                  collect (subseq records (1+ at) (+ at 1 (aref records at)))))
          (list (simple-octets host)))
      (error 'type-error :datum host :expected-type '(or string vector))))

(defun reverse-lookup (address)
  "The host name for ADDRESS, an octet vector or address string."
  (let ((octets (if (stringp address) (first (resolve-host address)) (simple-octets address))))
    (checked (parked-operation 19 octets) "reverse lookup")))


;;; The compiler gives functions named in EGCL and EGCL-EXT fixed library
;;; entries, so these names live here and are imported where Evergreen
;;; spells them: EGCL::%SOCKET-* and the EGCL-EXT conditions.
(import '(%socket-connect %socket-listen %socket-accept %socket-close
          %socket-listener-ready-p %socket-local-port %socket-listener-local-name
          %socket-local-name %socket-peer-name %socket-read-timeout
          %socket-wait-for-input %socket-wait-for-any %socket-fd)
        :egcl)
(import '(io-timeout socket-os-error socket-os-error-errno socket-os-error-kind) :egcl-ext)
(export '(io-timeout socket-os-error socket-os-error-errno socket-os-error-kind) :egcl-ext)

(in-package :cl-user)
