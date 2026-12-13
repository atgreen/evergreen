;;; Store completed writes in reverse order. Drain into a single fresh
;;; string, copying from the end so no temporary reversal is needed.
(defstruct (%output (:constructor %open (&optional target)) (:copier nil))
  chunks (size 0) target closed)

(defun %make-string-output-stream (&key (element-type 'character))
  (%require (eq element-type 'character))
  (%open))

(defun %open-on-string (target &key (element-type 'character))
  (%require (and (stringp target) (array-has-fill-pointer-p target)
                 (eq element-type 'character)))
  (%open target))

(defun %close-output (stream)
  (setf (%output-closed stream) t))

(declaim (special *standard-output*))
(defun %send (destination text)
  (when (eq destination t) (setf destination *standard-output*))
  (unless destination (return-from %send text))
  (unless (%output-p destination)
    (setf destination (%stream-endpoint destination nil)))
  (unless (%output-p destination)
    (dolist (stream (broadcast-stream-streams destination)) (%send stream text))
    (return-from %send nil))
  (when (%output-closed destination) (error 'stream-error :stream destination))
  (let ((target (%output-target destination)))
    (when (or (eq target :stdout) (eq target :stderr))
      (unless (if (eq target :stdout) (%stdout text) (%stderr text))
        (error 'stream-error :stream destination))
      (return-from %send nil))
    ;; Write through immediately, including before a non-local exit.
    (if target
        (dotimes (i (length text)) (vector-push-extend (char text i) target))
        (let ((size (+ (%output-size destination) (length text))))
          (setf (%output-chunks destination) (cons text (%output-chunks destination)))
          (setf (%output-size destination) size))))
  nil)

(defun %get-output-stream-string (stream)
  (%require (not (or (%output-closed stream) (%output-target stream))))
  (let* ((pos (%output-size stream)) (result (make-string pos))
         (chunks (%output-chunks stream)))
    (loop while chunks do
      (let* ((text (car chunks)) (n (length text)))
        (setf pos (- pos n))
        (dotimes (i n) (setf (char result (+ pos i)) (char text i)))
        (setf chunks (cdr chunks))))
    (setf (%output-chunks stream) nil)
    (setf (%output-size stream) 0)
    result))

(defun %write-string (string &optional stream &key (start 0) end)
  ;; The caller may modify the source as soon as WRITE-STRING returns.
  (%require (stringp string))
  (let* ((limit (if end end (length string))) (n (- limit start)))
    (%require (typep start '(integer 0 4294967293)))
    (%require (typep n '(integer 0 4294967293)))
    (%require (typep (- (length string) limit) '(integer 0 4294967293)))
    (let ((copy (make-string n)))
      (dotimes (i n) (setf (char copy i) (char string (+ start i))))
      (%send (if (eq stream t) *terminal-io* (or stream t)) copy)))
  string)

(defun %write-char (ch &optional stream)
  (%send (if (eq stream t) *terminal-io* (or stream t)) (make-string 1 :initial-element ch))
  ch)

(defun %princ (object &optional stream)
  (%format (if (eq stream t) *terminal-io* (or stream t)) "~A" object)
  object)

(defun %string (designator)
  (if (stringp designator) designator
      (if (characterp designator) (make-string 1 :initial-element designator)
          (progn (%require (symbolp designator)) (format nil "~A" designator)))))

(defun %format (destination control &rest args)
  (if (functionp control)
      (let ((stream (if destination destination (make-string-output-stream))))
        (apply control stream args)
        (if destination nil (get-output-stream-string stream)))
      (%send destination (%render-list control args))))
