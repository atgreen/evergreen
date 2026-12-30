;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct (string-output (:constructor string-output (stream))) stream (contents ""))

(defun output-stream (port)
  (if (string-output-p port) (string-output-stream port) port))

(defun output-contents (port)
  ;; The host drains a string stream on extraction. Scheme retains it.
  (setf (string-output-contents port)
        (concatenate 'string (string-output-contents port)
                     (get-output-stream-string (string-output-stream port)))))

(defun read-datum (source)
  (handler-case
      (let ((node (read-form source)))
        (if node (datum node) :eof))
    (error (condition)
      (signal-exception (scheme-error (princ-to-string condition) nil :read) nil))))

(defun input-file (name)
  (handler-case (make-source :stream (open name :direction :input) :name name)
    (error (condition)
      (signal-exception (scheme-error (princ-to-string condition) (list name) :file) nil))))

(defun port-procedures (bind)
  (funcall bind "open-input-file" #'input-file)
  (funcall bind "close-input-port" (lambda (port) (close (source-stream port)) +unspecified+))
  (funcall bind "open-input-string"
           (lambda (text) (make-source :stream (make-string-input-stream text) :name "<string>")))
  (funcall bind "open-output-string" (lambda () (string-output (make-string-output-stream))))
  (funcall bind "get-output-string" #'output-contents)
  (funcall bind "file-error?" (lambda (x) (boolean-value (and (scheme-error-p x)
                                                             (eq :file (scheme-error-kind x))))))
  (funcall bind "read-error?" (lambda (x) (boolean-value (and (scheme-error-p x)
                                                             (eq :read (scheme-error-kind x))))))
  (funcall bind "read" (lambda (&optional (port (make-source :stream *standard-input* :name "<stdin>")))
                         (read-datum port)))
  (funcall bind "eof-object?" (lambda (x) (boolean-value (eq x :eof))))
  (funcall bind "write-shared"
           (lambda (x &optional (port *standard-output*))
             (let ((*standard-output* (output-stream port))) (write-value x t))))
  (funcall bind "write"
           (lambda (x &optional (port *standard-output*))
             (let ((*standard-output* (output-stream port))) (write-value x))))
  (funcall bind "display"
           (lambda (x &optional (port *standard-output*))
             (let ((*standard-output* (output-stream port)))
               (if (or (characterp x) (stringp x)) (princ x) (write-value x)))
             +unspecified+))
  (funcall bind "newline"
           (lambda (&optional (port *standard-output*))
             (terpri (output-stream port)) +unspecified+)))
