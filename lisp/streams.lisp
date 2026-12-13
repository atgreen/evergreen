;;; Store completed writes in reverse order. Drain into a single fresh
;;; string, copying from the end so no temporary reversal is needed.
(defstruct (%output (:constructor %open ()) (:copier nil))
  chunks (size 0))

(defun %make-string-output-stream (&key (element-type 'character))
  (%require (eq element-type 'character))
  (%open))

(defun %send (destination text)
  (if destination
      (let ((size (+ (%output-size destination) (length text))))
        (setf (%output-chunks destination) (cons text (%output-chunks destination)))
        (setf (%output-size destination) size)
        nil)
      text))

(defun %get-output-stream-string (stream)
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

(defun %write-string (string stream &key (start 0) end)
  ;; The caller may modify the source as soon as WRITE-STRING returns.
  (%require (stringp string))
  (let* ((limit (if end end (length string))) (n (- limit start)))
    (%require (typep start '(integer 0 4294967293)))
    (%require (typep n '(integer 0 4294967293)))
    (%require (typep (- (length string) limit) '(integer 0 4294967293)))
    (let ((copy (make-string n)))
      (dotimes (i n) (setf (char copy i) (char string (+ start i))))
      (%send stream copy)))
  string)

(defun %write-char (ch stream)
  (%send stream (make-string 1 :initial-element ch))
  ch)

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
