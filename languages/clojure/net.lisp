;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; evergreen.net keeps the runtime's integer handles private. A connected
;; socket is already a duplex UTF-8 stream and works with *in* and *out*.
(defstruct net-listener handle (lock (egcl-thread:make-mutex)))

(defun listener-handle (listener)
  (check-type listener net-listener)
  (egcl-thread:with-mutex ((net-listener-lock listener))
    (or (net-listener-handle listener) (error "listener is closed"))))

(defun close-listener (listener)
  (egcl-thread:with-mutex ((net-listener-lock listener))
    (when (net-listener-handle listener)
      (egcl-sockets:socket-close (net-listener-handle listener))
      (setf (net-listener-handle listener) nil))))

(defun net-connection (socket)
  (check-type socket egcl-sockets:socket-stream)
  socket)

(defun net-close (socket)
  (if (net-listener-p socket) (close-listener socket)
      (egcl-sockets:socket-close (net-connection socket)))
  nil)

(defun net-local-port (socket)
  (nth-value 1 (egcl-sockets:socket-local-name
                (if (net-listener-p socket) (listener-handle socket) (net-connection socket)))))

(defun net-peer-port (socket)
  (nth-value 1 (egcl-sockets:socket-peer-name (net-connection socket))))

(defun net-listen (host-or-port &optional (port nil supplied))
  (let ((host (if supplied (require-text host-or-port) "127.0.0.1"))
        (number (if supplied port host-or-port)))
    (check-type number (integer 0 65535))
    (make-net-listener :handle (egcl-sockets:socket-listen host number))))

(defun net-open (opener options)
  ;; Validate everything before opening a socket or consuming an accept.
  (let (timeout read-ms write-ms stream configured)
    (when options
      (unless (and (pmap-p options) (not (pmap-set-p options)))
        (error "expected a TCP options map"))
      (each-entry options
        (lambda (key ms)
          (check-type ms (integer 1 2147483647))
          (cond ((eq key (keyword-name "timeout-ms")) (setf timeout ms))
                ((eq key (keyword-name "read-timeout-ms")) (setf read-ms ms))
                ((eq key (keyword-name "write-timeout-ms")) (setf write-ms ms))
                (t (error "unknown TCP option ~A" (str key)))))))
    (unwind-protect
         (progn
           (setf stream (funcall opener timeout))
           (when read-ms
             (setf (egcl-sockets:socket-option stream :receive-timeout) (/ read-ms 1000)))
           (when write-ms
             (setf (egcl-sockets:socket-option stream :send-timeout) (/ write-ms 1000)))
           (setf configured t)
           stream)
      (when (and stream (not configured)) (close stream :abort t)))))

(defun net-connect (host port &optional options)
  (check-type port (integer 1 65535))
  (net-open (lambda (ms)
              (egcl-sockets:socket-connect (require-text host) port :element-type 'character
                                           :timeout (and ms (/ ms 1000))))
            options))

(defun accept-before-timeout (handle ms)
  ;; A competing accept can take the connection after readiness. Retry
  ;; without ever starting a fresh timeout or blocking past the deadline.
  (let ((deadline (+ (get-internal-real-time) (ceiling (* ms internal-time-units-per-second) 1000))))
    (loop for remaining = (ceiling (* 1000 (- deadline (get-internal-real-time)))
                                    internal-time-units-per-second)
          while (and (plusp remaining)
                     (egcl-sockets:%socket-listener-ready-p handle remaining))
          thereis (egcl-sockets:socket-accept handle :wait nil :element-type 'character)
          finally (error 'egcl-sockets:socket-os-error :pathname nil :kind :timeout
                         :format-control "TCP accept timed out" :format-arguments nil))))

(defun net-accept (listener &optional options)
  (let ((handle (listener-handle listener)))
    (net-open (lambda (ms)
                (if ms (accept-before-timeout handle ms)
                    (egcl-sockets:socket-accept handle :element-type 'character)))
              options)))

(defun net-error-kind (condition)
  (let ((kind (egcl-sockets:socket-os-error-kind condition)))
    (when kind (keyword-name (string-downcase (symbol-name kind))))))

(defun net-procedures (bind)
  (funcall bind "listen" #'net-listen)
  (funcall bind "accept" #'net-accept)
  (funcall bind "connect" #'net-connect)
  (funcall bind "local-port" #'net-local-port)
  (funcall bind "peer-port" #'net-peer-port)
  (funcall bind "close!" #'net-close)
  (funcall bind "error-kind" #'net-error-kind))
