;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; A FIFO or character device has no seek position. Poll through the
;; runtime's descriptor reader and retain lookahead for the next read.
(defclass device-input ()
  ((fd :initarg :fd :reader device-fd)
   (bytes :initform (make-array 4 :element-type '(unsigned-byte 8)))
   (end :initform 0)
   (pending :initform nil)))

(defclass text-device (device-input egcl-gray-streams:fundamental-character-input-stream) ())
(defclass binary-device (device-input egcl-gray-streams:fundamental-binary-input-stream) ())

(defun device-input-p (name)
  (member (logand #o170000 (egcl-posix:stat-mode (egcl-posix:stat name)))
          '(#o010000 #o020000)))

(defun open-device (name binary)
  (let ((fd (egcl-posix:open name egcl-posix:o-rdonly)))
    (handler-case (make-instance (if binary 'binary-device 'text-device) :fd fd)
      (error (condition) (egcl-posix:close fd) (error condition)))))

(defun read-device (stream poll)
  ;; A partial UTF-8 scalar survives a timeout. Never wait for extra
  ;; bytes after the first complete character or byte.
  (with-slots (fd bytes end pending) stream
    (when pending (return-from read-device (shiftf pending nil)))
    (let ((binary (typep stream 'binary-device)))
      (loop
        (let ((width (cond ((or binary (zerop end)) 1)
                           ((< (aref bytes 0) #x80) 1)
                           ((<= #xc2 (aref bytes 0) #xdf) 2)
                           ((<= #xe0 (aref bytes 0) #xef) 3)
                           ((<= #xf0 (aref bytes 0) #xf4) 4)
                           (t (setf end 0) (error "invalid UTF-8 lead byte")))))
          (when (= end width)
            (setf end 0)
            (return (if binary (aref bytes 0)
                        (char (egcl-ports::octets-to-string bytes :end width) 0))))
          (multiple-value-bind (n status)
              (egcl-terminal:read-octets bytes :fd fd :start end :end width
                                               :timeout (and poll 0))
            (case status
              (:data (incf end n))
              (:timeout (when poll (return nil)))
              (:eof (unless (zerop end)
                      (setf end 0)
                      (error "incomplete UTF-8 character"))
                    (return :eof)))))))))

(defun device-ready-p (stream)
  (with-slots (pending) stream
    (or pending (setf pending (read-device stream t)))))

(defmethod egcl-gray-streams:stream-read-char ((stream text-device))
  (read-device stream nil))

(defmethod egcl-gray-streams:stream-unread-char ((stream text-device) ch)
  (setf (slot-value stream 'pending) ch)
  nil)

(defmethod egcl-gray-streams:stream-read-byte ((stream binary-device))
  (read-device stream nil))
