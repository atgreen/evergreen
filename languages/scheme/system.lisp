;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defvar *command-line* nil)

(defun emergency-exit (&optional (status +true+))
  (egcl-ext:exit :code (cond ((eq status +true+) 0)
                             ((typep status '(unsigned-byte 8)) status)
                             (t 1))))

(defun normal-exit (&optional (status +true+))
  (setf *continuation* nil)
  (push-next (lambda (ignored)
               (declare (ignore ignored))
               (emergency-exit status)))
  (switch-winds nil +unspecified+))

(defun initial-environment ()
  ;; The Linux process file contains NUL-separated name=value strings.
  ;; Split only on the first equals sign. Values may contain newlines.
  (with-open-file (in "/proc/self/environ")
    (loop for entry = (with-output-to-string (out)
                        (loop for ch = (read-char in nil)
                              while (and ch (plusp (char-code ch))) do (write-char ch out)))
          for split = (position #\= entry)
          while (plusp (length entry))
          when split collect (cons (subseq entry 0 split) (subseq entry (1+ split))))))

(defun scheme-delete-file (name)
  (handler-case (progn (delete-file (require-string name)) +unspecified+)
    (error (condition)
      (signal-exception (scheme-error (princ-to-string condition) (list name) :file) nil))))

(defun current-second ()
  ;; Approximate TAI with UTC plus the offset in IERS Bulletin C 72.
  (multiple-value-bind (seconds nanoseconds) (egcl-ext:get-precise-time)
    (+ (- seconds 2208988800) 37 (/ nanoseconds 1d9))))

(defun scheme-features ()
  (append (mapcar #'identifier
                  (list "r7rs" "evergreen" "ratios" "full-unicode"
                        (string-downcase (software-type)) (string-downcase (machine-type))))
          (srfi-features)))

(defun system-procedures (bind)
  (funcall bind "exit" #'normal-exit)
  (funcall bind "emergency-exit" #'emergency-exit)
  (funcall bind "command-line" (lambda () (copy-list *command-line*)))
  (funcall bind "get-environment-variable" (lambda (name) (or (egcl-ext:getenv name) +false+)))
  (funcall bind "get-environment-variables" #'initial-environment)
  (funcall bind "features" #'scheme-features)
  (funcall bind "current-second" #'current-second)
  (funcall bind "current-jiffy" #'get-internal-real-time)
  (funcall bind "jiffies-per-second" (lambda () internal-time-units-per-second))
  (funcall bind "file-exists?" (lambda (name) (boolean-value (probe-file (require-string name)))))
  (funcall bind "delete-file" #'scheme-delete-file))
