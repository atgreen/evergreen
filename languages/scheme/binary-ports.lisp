;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defun require-binary (port direction)
  (unless (port-binary (require-port port direction)) (error "expected a binary port"))
  port)

(defun check-byte-range (bytes start end)
  (unless (and (bytevector-p bytes) (integerp start) (integerp end)
               (<= 0 start end (length bytes)))
    (error "invalid bytevector or range")))

(defun next-u8 (port)
  ;; Peeking and block reads share one pending octet, including when
  ;; the underlying stream cannot seek backwards.
  (cond ((port-pending port) (prog1 (port-pending port) (setf (port-pending port) nil)))
        ((port-stream port) (read-byte (port-stream port) nil :eof))
        ((< (port-index port) (length (port-buffer port)))
         (prog1 (aref (port-buffer port) (port-index port)) (incf (port-index port))))
        (t :eof)))

(defun read-into (bytes &optional (port (funcall *current-input*)) (start 0) (end (length bytes)))
  (check-byte-range bytes start end)
  (require-binary port :input)
  (loop for i from start below end for byte = (next-u8 port) do
    (when (eq byte :eof) (return-from read-into (if (= i start) :eof (- i start))))
    (setf (aref bytes i) byte))
  (- end start))

(defun read-bytes (n &optional (port (funcall *current-input*)))
  (unless (typep n '(integer 0)) (error "invalid byte count"))
  (let* ((bytes (make-array n :element-type '(unsigned-byte 8)))
         (count (read-into bytes port)))
    (cond ((eq count :eof) :eof) ((= count n) bytes) (t (subseq bytes 0 count)))))

(defun emit-u8 (byte port)
  (if (port-stream port)
      (write-byte byte (port-stream port))
      (vector-push-extend byte (port-buffer port)))
  +unspecified+)

(defun write-bytes (bytes &optional (port (funcall *current-output*)) (start 0) (end (length bytes)))
  (check-byte-range bytes start end)
  (require-binary port :output)
  (loop for i from start below end do (emit-u8 (aref bytes i) port))
  +unspecified+)

(defun binary-port-procedures (bind)
  (funcall bind "binary-port?" (lambda (x) (boolean-value (and (port-p x) (port-binary x)))))
  (funcall bind "open-input-bytevector"
           (lambda (bytes)
             (unless (bytevector-p bytes) (error "expected a bytevector"))
             (make-port :direction :input :binary t :buffer bytes)))
  (funcall bind "open-output-bytevector"
           (lambda ()
             (make-port :direction :output :binary t
                        :buffer (make-array 64 :element-type '(unsigned-byte 8)
                                            :adjustable t :fill-pointer 0))))
  (funcall bind "get-output-bytevector"
           (lambda (port)
             (unless (and (direction-p port :output) (port-binary port) (port-buffer port))
               (error "expected a bytevector output port"))
             (copy-seq (port-buffer port))))
  (funcall bind "read-u8" (lambda (&optional (port (funcall *current-input*)))
                            (next-u8 (require-binary port :input))))
  (funcall bind "peek-u8" (lambda (&optional (port (funcall *current-input*)))
                            (require-binary port :input)
                            (setf (port-pending port) (next-u8 port))))
  (funcall bind "u8-ready?"
           (lambda (&optional (port (funcall *current-input*)))
             (let ((stream (port-stream (require-binary port :input))))
               (boolean-value (or (port-pending port) (not (typep stream 'binary-device))
                                  (device-ready-p stream))))))
  (funcall bind "read-bytevector!" #'read-into)
  (funcall bind "read-bytevector" #'read-bytes)
  (funcall bind "write-bytevector" #'write-bytes)
  (funcall bind "write-u8"
           (lambda (byte &optional (port (funcall *current-output*)))
             (unless (typep byte '(unsigned-byte 8)) (error "expected a byte"))
             (emit-u8 byte (require-binary port :output)))))
