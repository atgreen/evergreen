;;; Store completed writes in reverse order. Drain into a single fresh
;;; string, copying from the end so no temporary reversal is needed.
(defstruct (%output (:constructor %open (&optional target)) (:copier nil))
  chunks (size 0) target closed mid-line)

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
(defun %mid-line (destination)
  (when (eq destination t) (setf destination *standard-output*))
  (when destination
    (let ((stream (%stream-endpoint destination nil)))
      (cond ((%output-p stream)
             (let ((target (%output-target stream)))
               (if (stringp target)
                   (and (plusp (length target)) (not (eql (char target (1- (length target))) #\Newline)))
                   (%output-mid-line stream))))
            ((%input-p stream) (%input-mid-line stream))
            (t (some #'%mid-line (broadcast-stream-streams stream)))))))

(defun %fresh-line (&optional stream)
  (let ((out (if (eq stream t) *terminal-io* (or stream *standard-output*))))
    (when (%mid-line out) (%terpri out) t)))

(defun %send (destination text)
  (when (eq destination t) (setf destination *standard-output*))
  (unless destination (return-from %send text))
  (unless (%output-p destination)
    (setf destination (%stream-endpoint destination nil)))
  (when (%input-p destination)
    (%send-file destination text nil)
    (return-from %send nil))
  (unless (%output-p destination)
    (dolist (stream (broadcast-stream-streams destination)) (%send stream text))
    (return-from %send nil))
  (when (%output-closed destination) (error 'stream-error :stream destination))
  (when (plusp (length text))
    (setf (%output-mid-line destination) (not (eql (char text (1- (length text))) #\Newline))))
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
    (setf (%output-size stream) 0 (%output-mid-line stream) nil)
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

(defun %write-line (string &optional stream &key (start 0) end)
  (%write-string string stream :start start :end end)
  (%terpri stream)
  string)

(defun %write-char (ch &optional stream)
  (%send (if (eq stream t) *terminal-io* (or stream t)) (make-string 1 :initial-element ch))
  ch)

(defun %terpri (&optional stream)
  (%write-char #\Newline stream)
  nil)

(defun %write-sequence (seq stream &key (start 0) end)
  (let ((limit (or end (length seq))))
    (%require (and (integerp start) (integerp limit) (<= 0 start)
                   (<= start limit) (<= limit (length seq))))
    (when (and (%input-p stream) (%input-binary stream))
      (when (and (zerop start) (plusp limit) (= limit (length seq))
                 (typep seq '(simple-array (unsigned-byte 8) (*))))
        (%send-file stream seq t)
        (return-from %write-sequence seq))
      (dotimes (offset (- limit start))
        (write-byte (elt seq (+ start offset)) stream))
      (return-from %write-sequence seq))
    (if (stringp seq)
        (%write-string seq stream :start start :end limit)
        (let ((text (make-string (- limit start)))
              (tail (when (listp seq) (nthcdr start seq))))
          (dotimes (i (length text))
            (setf (char text i) (if tail (pop tail) (aref seq (+ i start)))))
          (%send stream text))))
  seq)

(defun %princ (object &optional stream)
  (%format (if (eq stream t) *terminal-io* (or stream t)) "~A" object)
  object)

(defun %string (designator)
  (if (stringp designator) designator
      (if (characterp designator) (make-string 1 :initial-element designator)
          (progn (%require (symbolp designator)) (%text-op 1 designator nil)))))

;;; Printer entry points over FORMAT's ~S and ~A renderers. Pretty
;;; printing and the remaining *PRINT-...* controls are not modelled.
(defun %print-destination (stream)
  (if (eq stream t) *terminal-io* (or stream t)))

(declaim (special *print-escape*))
(defun %prin1 (object &optional stream)
  (%format (%print-destination stream) "~S" object)
  object)

(defun %print (object &optional stream)
  (let ((dest (%print-destination stream)))
    (%format dest "~%~S " object))
  object)

(defun %pprint (object &optional stream)
  (%format (%print-destination stream) "~%~S" object)
  (values))

(defun %prin1-to-string (object) (%format nil "~S" object))
(defun %princ-to-string (object) (%format nil "~A" object))

(defun %write (object &key (stream nil) (escape *print-escape*) &allow-other-keys)
  (%format (%print-destination stream) (if escape "~S" "~A") object)
  object)

(defun %write-to-string (object &key (escape *print-escape*) &allow-other-keys)
  (%format nil (if escape "~S" "~A") object))

;;; Output is unbuffered, so there is nothing to discard.
(defun %clear-output (&optional stream) (declare (ignore stream)) nil)

;;; Minimal environment inspection. There is no inspector or editor.
(defun %describe (object &optional stream)
  (let ((dest (%print-destination stream)))
    (%format dest "~&~S~%  [~A]~%" object (type-of object)))
  (values))

(defun %inspect (object) (%describe object))

(defun %room (&optional (verbosity :default))
  (declare (ignore verbosity))
  (%format t "~&Heap statistics are not available.~%")
  (values))

(defun %dribble (&optional pathname)
  (declare (ignore pathname))
  (values))

(defun %ed (&optional x)
  (declare (ignore x))
  (error "ED is not supported."))
