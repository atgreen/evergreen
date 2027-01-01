;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct port direction stream source buffer binary (index 0) pending (open t))
(defvar *current-input*)
(defvar *current-output*)
(defvar *current-error*)

(defun text-input (stream name &optional private)
  ;; A file or a string has no other reader, so its source may read ahead.
  (make-port :direction :input :stream stream
             :source (make-source :stream stream :name name
                                  :text (and private (make-string 4096)))))

(defun direction-p (port direction)
  (and (port-p port) (eq direction (port-direction port))))

(defun require-port (port direction)
  (unless (direction-p port direction) (error "expected ~A port" direction))
  (unless (port-open port) (error "closed port"))
  port)

(defun port-parameter (direction stream)
  (register-parameter (if (eq direction :input) (text-input stream "<stdin>")
                          (make-port :direction :output :stream stream))
                      (lambda (port) (require-port port direction))))

(defun input-source (port)
  ;; Only an open textual input port has a source.
  (or (and (port-p port) (port-open port) (port-source port))
      (port-source (require-port port :input))
      (error "expected a textual input port")))

(defun output-stream (port)
  (when (port-binary (require-port port :output)) (error "expected a textual output port"))
  (port-stream port))

(defun drain-text (port)
  (setf (port-buffer port)
        (concatenate 'string (port-buffer port) (get-output-stream-string (port-stream port)))))

(defun close-port (port &optional direction)
  (when (and direction (not (direction-p port direction))) (error "expected ~A port" direction))
  (when (port-open port)
    (when (stringp (port-buffer port)) (drain-text port))
    (let ((stream (port-stream port)))
      (when (typep stream 'device-input) (egcl-posix:close (device-fd stream)))
      (when stream (close stream)))
    (setf (port-open port) nil))
  +unspecified+)

(defun call-with-port (port proc)
  ;; R7RS closes the port on normal return. Escaping through a saved
  ;; continuation may leave the port open for subsequent re-entry.
  (unless (port-p port) (error "expected a port"))
  (let ((answer (scall proc port)))
    (close-port port)
    answer))

(defun output-contents (port)
  ;; Extraction drains the host stream. Retain a private copy so the
  ;; caller can change its result without changing future extractions.
  (unless (stringp (port-buffer port)) (error "expected a string output port"))
  (when (port-open port) (drain-text port))
  (copy-seq (port-buffer port)))

(defun read-datum (source)
  (handler-case
      (multiple-value-bind (node shared) (read-form source)
        (if node (datum node shared) :eof))
    (error (condition)
      (signal-exception (scheme-error (princ-to-string condition) nil :read) nil))))

(defun file-port (name direction &optional binary)
  ;; Choose exclusive creation when the destination already exists.
  (handler-case
      (let ((stream (if (and (eq direction :input) (device-input-p (require-string name)))
                        (open-device name binary)
                        (open (require-string name) :direction direction
                              :element-type (if binary '(unsigned-byte 8) 'character)
                              :if-exists :error))))
        (if (and (not binary) (eq direction :input))
            (text-input stream name (not (device-input-p name)))
            (make-port :direction direction :stream stream :binary binary)))
    (error (condition)
      (signal-exception (scheme-error (princ-to-string condition) (list name) :file) nil))))

(defun call-with-file (name direction proc)
  (let ((port (file-port name direction)))
    ;; An open error transfers control to the Scheme exception handler.
    (if (port-p port) (call-with-port port proc) port)))

(defun redirect-file (name direction thunk)
  (let ((current (if (eq direction :input) *current-input* *current-output*)))
    (call-with-file name direction
                    (lambda (port) (parameterize thunk current port)))))

(defun file-port-procedures (bind)
  (funcall bind "open-input-file" (lambda (name) (file-port name :input)))
  (funcall bind "open-output-file" (lambda (name) (file-port name :output)))
  (funcall bind "open-binary-input-file" (lambda (name) (file-port name :input t)))
  (funcall bind "open-binary-output-file" (lambda (name) (file-port name :output t)))
  (funcall bind "call-with-input-file" (lambda (name proc) (call-with-file name :input proc)))
  (funcall bind "call-with-output-file" (lambda (name proc) (call-with-file name :output proc)))
  (funcall bind "with-input-from-file" (lambda (name thunk) (redirect-file name :input thunk)))
  (funcall bind "with-output-to-file" (lambda (name thunk) (redirect-file name :output thunk))))

(defun port-read-line (source)
  (if (null (ahead source)) :eof
      (with-output-to-string (out)
        (loop for ch = (take source) while ch do
          (case ch
            (#\Newline (return))
            (#\Return (when (eql (ahead source) #\Newline) (take source)) (return))
            (otherwise (write-char ch out)))))))

(defun port-read-string (n &optional (port (funcall *current-input*)))
  (unless (typep n '(integer 0)) (error "invalid string length"))
  (let ((source (input-source port)))
    (if (and (plusp n) (null (ahead source))) :eof
        (with-output-to-string (out)
          (loop repeat n for ch = (take source) while ch do (write-char ch out))))))

(defun port-writer (&optional shared display)
  (lambda (x &optional (port (funcall *current-output*)))
    (let ((*standard-output* (output-stream port))) (write-value x shared display))))

(defun port-procedures (bind)
  (funcall bind "current-input-port" *current-input*)
  (funcall bind "current-output-port" *current-output*)
  (funcall bind "current-error-port" *current-error*)
  (funcall bind "port?" (lambda (x) (boolean-value (port-p x))))
  (funcall bind "textual-port?" (lambda (x) (boolean-value (and (port-p x) (not (port-binary x))))))
  (binary-port-procedures bind)
  (funcall bind "call-with-port" #'call-with-port)
  (funcall bind "close-port" (lambda (port) (close-port port)))
  (flet ((direction-procedures (word direction)
           (funcall bind (concatenate 'string word "-port?")
                    (lambda (x) (boolean-value (direction-p x direction))))
           (funcall bind (concatenate 'string word "-port-open?")
                    (lambda (x) (boolean-value (and (direction-p x direction) (port-open x)))))
           (funcall bind (concatenate 'string "close-" word "-port")
                    (lambda (x) (close-port x direction)))))
    (direction-procedures "input" :input)
    (direction-procedures "output" :output))
  (file-port-procedures bind)
  (funcall bind "open-input-string"
           (lambda (text) (text-input (make-string-input-stream (require-string text)) "<string>" t)))
  (funcall bind "open-output-string"
           (lambda () (make-port :direction :output :stream (make-string-output-stream) :buffer "")))
  (funcall bind "get-output-string" #'output-contents)
  (funcall bind "file-error?" (lambda (x) (boolean-value (and (scheme-error-p x)
                                                             (eq :file (scheme-error-kind x))))))
  (funcall bind "read-error?" (lambda (x) (boolean-value (and (scheme-error-p x)
                                                             (eq :read (scheme-error-kind x))))))
  (funcall bind "read" (lambda (&optional (port (funcall *current-input*)))
                         (read-datum (input-source port))))
  (funcall bind "eof-object" (lambda () :eof))
  (funcall bind "eof-object?" (lambda (x) (boolean-value (eq x :eof))))
  (funcall bind "char-ready?"
           (lambda (&optional (port (funcall *current-input*)))
             (let* ((source (input-source port)) (in (source-stream source)))
               (boolean-value
                (cond ((source-pending-sharp source))
                      ((< (source-at source) (source-end source)))
                      ((typep in 'text-device) (device-ready-p in))
                      ((eq in *standard-input*)
                       (let ((ch (read-char-no-hang in nil :eof)))
                         (when (characterp ch) (unread-char ch in))
                         ch))
                      (t t))))))
  (funcall bind "peek-char" (lambda (&optional (port (funcall *current-input*)))
                              (or (ahead (input-source port)) :eof)))
  (funcall bind "read-char" (lambda (&optional (port (funcall *current-input*)))
                              (or (take (input-source port)) :eof)))
  (funcall bind "read-line" (lambda (&optional (port (funcall *current-input*)))
                              (port-read-line (input-source port))))
  (funcall bind "read-string" #'port-read-string)
  (funcall bind "write-shared" (port-writer t))
  (funcall bind "write" (port-writer))
  (funcall bind "write-simple" (port-writer))
  (funcall bind "display" (port-writer nil t))
  (funcall bind "write-char"
           (lambda (ch &optional (port (funcall *current-output*)))
             (write-char ch (output-stream port)) +unspecified+))
  (funcall bind "write-string"
           (lambda (text &optional (port (funcall *current-output*)) (start 0) (end (length text)))
             (write-string (require-string text) (output-stream port) :start start :end end)
             +unspecified+))
  (funcall bind "newline"
           (lambda (&optional (port (funcall *current-output*)))
             (terpri (output-stream port)) +unspecified+))
  (funcall bind "flush-output-port"
           (lambda (&optional (port (funcall *current-output*)))
             (require-port port :output)
             (when (port-stream port) (finish-output (port-stream port)))
             +unspecified+)))
