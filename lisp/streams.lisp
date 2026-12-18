;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Store writes in reverse order. A chunk is a complete string or
;;; (buffer . start) for a run of characters. START is the absolute
;;; offset in the output. The stream size gives the end of the newest
;;; chunk. Draining backwards gives the end of each preceding chunk.
(defstruct (%output (:constructor %open (&optional target)) (:copier nil))
  chunks (size 0) target closed mid-line)

;;; Standard output and error have a keyword target; they are not
;;; string streams.
(defun %output-stream-type (stream)
  (let ((target (%output-target stream)))
    (if (or (null target) (stringp target)) 'string-stream 'stream)))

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
                   ;; An extensible chunk ends at the stream position.
                   ;; Complete strings and terminal writes use the flag.
                   (let ((chunk (car (%output-chunks stream))))
                     (if (consp chunk)
                         (not (eql (char (car chunk) (1- (- (%output-size stream) (cdr chunk))))
                                   #\Newline))
                         (%output-mid-line stream))))))
            ((%input-p stream) (%input-mid-line stream))
            ((%gray-stream-p stream) (not (%gray :start-line-p stream)))
            (t (some #'%mid-line (broadcast-stream-streams stream)))))))

(defun %fresh-line (&optional stream)
  (let ((out (if (eq stream t) *terminal-io* (or stream *standard-output*))))
    (let ((end (%stream-endpoint out nil)))
      (when (and (not (%output-p end)) (%gray-stream-p end))
        (return-from %fresh-line (if (%gray :fresh-line end) t nil))))
    (when (%mid-line out) (%terpri out) t)))

(defun %send (destination text)
  (when (eq destination t) (setf destination *standard-output*))
  (unless destination (return-from %send text))
  (unless (%output-p destination)
    (setf destination (%stream-endpoint destination nil))
    (unless (%output-p destination)
      (cond ((%input-p destination) (%send-file destination text nil))
            ((%gray-stream-p destination) (%gray :write-string destination text))
            (t (dolist (stream (broadcast-stream-streams destination)) (%send stream text))))
      (return-from %send nil)))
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
        (when (plusp (length text))
          (let ((size (+ (%output-size destination) (length text))))
            (setf (%output-chunks destination) (cons text (%output-chunks destination)))
            (setf (%output-size destination) size)))))
  nil)

;; DEST is always a private, freshly allocated string. Keep the scalar
;; path for arrays with a fill pointer or displacement.
(defun %copy-into-buffer (dest to source from count)
  (let ((i 0))
    (loop while (< i count) do
      (let ((n (min 4096 (- count i))))
        (unless (egcl-prim:copy-characters dest (+ to i) source (+ from i) n)
          (dotimes (j n)
            (setf (char dest (+ to i j)) (char source (+ from i j)))))
        (incf i n)))))

(defun %get-output-stream-string (stream)
  (%require (not (or (%output-closed stream) (%output-target stream))))
  (let* ((pos (%output-size stream)) (result (make-string pos))
         (chunks (%output-chunks stream)))
    (loop while chunks do
      (let* ((chunk (car chunks))
             (text (if (consp chunk) (car chunk) chunk))
             (n (if (consp chunk) (- pos (cdr chunk)) (length text))))
        (setf pos (- pos n))
        (if (< n 8)
            (dotimes (i n) (setf (char result (+ pos i)) (char text i)))
            (%copy-into-buffer result pos text 0 n))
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
    ;; Keep short writes and characters in the same growing chunks.
    ;; A separately copied string would also end the current character run.
    (when (and (%output-p stream) (null (%output-target stream))
               (not (%output-closed stream)) (plusp n) (<= n 1024))
      (let* ((chunks (%output-chunks stream)) (chunk (car chunks))
             (size (%output-size stream)))
        (unless (and (consp chunk) (<= (+ (- size (cdr chunk)) n) (length (car chunk))))
          (let ((capacity (if (consp chunk) (min 1024 (* 2 (length (car chunk)))) 8)))
            (setf chunk (cons (make-string (max capacity n)) size))
            (setf (%output-chunks stream) (cons chunk chunks))))
        (let ((buffer (car chunk)) (pos (- size (cdr chunk))))
          (if (< n 8)
              (dotimes (i n)
                (setf (char buffer (+ pos i)) (char string (+ start i))))
              (%copy-into-buffer buffer pos string start n))
          (setf (%output-size stream) (+ size n))
          (return-from %write-string string))))
    (let ((copy (make-string n)))
      (%copy-into-buffer copy 0 string start n)
      (%send (if (eq stream t) *terminal-io* (or stream t)) copy)))
  string)

(defun %write-line (string &optional stream &key (start 0) end)
  (%write-string string stream :start start :end end)
  (%terpri stream)
  string)

(defun %write-char (ch &optional stream)
  (if (and (%output-p stream) (null (%output-target stream))
           (not (%output-closed stream)) (characterp ch))
      (let* ((chunks (%output-chunks stream))
             (chunk (car chunks))
             (size (%output-size stream)))
        (unless (and (consp chunk) (< (- size (cdr chunk)) (length (car chunk))))
          (let ((capacity (if (consp chunk) (min 1024 (* 2 (length (car chunk)))) 8)))
            (setf chunk (cons (make-string capacity) size))
            (setf (%output-chunks stream) (cons chunk chunks))))
        (setf (char (car chunk) (- size (cdr chunk))) ch)
        (setf (%output-size stream) (1+ size)))
      (%send (if (eq stream t) *terminal-io* (or stream t)) (make-string 1 :initial-element ch)))
  ch)

(defun %terpri (&optional stream)
  (%write-char #\Newline stream)
  nil)

(defun %write-sequence (seq stream &key (start 0) end)
  (let ((target (if (%output-p stream) stream (%stream-endpoint stream nil))))
    (when (and (not (%output-p target)) (%gray-stream-p target))
      (%gray :write-sequence target seq start (or end (length seq)))
      (return-from %write-sequence seq)))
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

(declaim (special *print-circle* *print-readably* *print-base* *print-radix*
                  *print-length* *print-level* *print-array* *print-case* *print-gensym*))

;;; The object printer already returns a fresh string. Keep the control
;;; string for diagnostics without parsing it or copying through FORMAT.
(defun %prin1-to-string (object)
  (%object-text object t *print-base* "~S" *print-radix*))

(defun %princ-to-string (object)
  (%object-text object nil *print-base* "~A" *print-radix*))

;;; WRITE and WRITE-TO-STRING bind each printer variable from its keyword.
;;; The pretty-printer keywords are accepted and ignored.
(defun %write (object &key (stream nil) (escape *print-escape*) (circle *print-circle*)
                      (readably *print-readably*) (base *print-base*) (radix *print-radix*)
                      (length *print-length*) (level *print-level*) (array *print-array*)
                      (case *print-case*) (gensym *print-gensym*)
                      &allow-other-keys)
  (let ((*print-circle* circle) (*print-readably* readably)
        (*print-base* base) (*print-radix* radix) (*print-length* length)
        (*print-level* level) (*print-array* array) (*print-case* case) (*print-gensym* gensym))
    (%format (%print-destination stream) (if (or escape readably) "~S" "~A") object))
  object)

(defun %write-to-string (object &key (escape *print-escape*) (circle *print-circle*)
                                (readably *print-readably*) (base *print-base*)
                                (radix *print-radix*) (length *print-length*)
                                (level *print-level*) (array *print-array*)
                                (case *print-case*) (gensym *print-gensym*) &allow-other-keys)
  (let ((*print-circle* circle) (*print-readably* readably)
        (*print-base* base) (*print-radix* radix) (*print-length* length)
        (*print-level* level) (*print-array* array) (*print-case* case) (*print-gensym* gensym))
    (if (or escape readably) (%prin1-to-string object) (%princ-to-string object))))

;;; Output is unbuffered, so there is nothing to discard.
(defun %clear-output (&optional stream)
  (let ((out (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-output*)) nil)))
    (when (%gray-stream-p out) (%gray :clear-output out)))
  nil)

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

;;; Pretty printer interface. Output is never pretty printed, so there
;;; is no logical block and the layout directives have no effect.
(defun %pprint-list (stream list colon-p)
  ;; The ordinary printer handles *PRINT-CIRCLE*, *PRINT-LENGTH*, dotted
  ;; tails and cycles. Without COLON-P the outer parentheses are omitted.
  (let ((dest (%print-destination stream)))
    (if (or colon-p (not (consp list)))
        (%format dest "~S" list)
        (let ((text (%format nil "~S" list)))
          (if (and (> (length text) 1) (eql (char text 0) #\()
                   (eql (char text (1- (length text))) #\)))
              (%format dest "~A" (subseq text 1 (1- (length text))))
              (%format dest "~A" text))))
    nil))

(defun %pprint-fill (stream list &optional (colon-p t) at-sign-p)
  (declare (ignore at-sign-p))
  (%pprint-list stream list colon-p))
(defun %pprint-linear (stream list &optional (colon-p t) at-sign-p)
  (declare (ignore at-sign-p))
  (%pprint-list stream list colon-p))
(defun %pprint-tabular (stream list &optional (colon-p t) at-sign-p (tabsize 16))
  (declare (ignore at-sign-p tabsize))
  (%pprint-list stream list colon-p))

(defun %pprint-newline (kind &optional stream)
  (declare (ignore stream))
  (unless (member kind '(:linear :fill :miser :mandatory))
    (error 'type-error :datum kind :expected-type '(member :linear :fill :miser :mandatory)))
  nil)

(defun %pprint-indent (relative-to n &optional stream)
  (declare (ignore n stream))
  (unless (member relative-to '(:block :current))
    (error 'type-error :datum relative-to :expected-type '(member :block :current)))
  nil)

(defun %pprint-tab (kind colnum colinc &optional stream)
  (declare (ignore colnum colinc stream))
  (unless (member kind '(:line :section :line-relative :section-relative))
    (error 'type-error :datum kind
                       :expected-type '(member :line :section :line-relative :section-relative)))
  nil)

;;; A dispatch table maps each type specifier to (FUNCTION . PRIORITY).
(defstruct (%pprint-table (:constructor %new-pprint-table ()) (:copier nil))
  (entries nil))

(declaim (special *print-pprint-dispatch*))
(defun %current-pprint-table ()
  (if (%pprint-table-p *print-pprint-dispatch*)
      *print-pprint-dispatch*
      (setf *print-pprint-dispatch* (%new-pprint-table))))

(defun %copy-pprint-dispatch (&optional (table nil supplied))
  (let ((source (if supplied table (%current-pprint-table)))
        (copy (%new-pprint-table)))
    (when source
      (%require (%pprint-table-p source))
      (setf (%pprint-table-entries copy) (copy-alist (%pprint-table-entries source))))
    copy))

(defun %set-pprint-dispatch (type function &optional (priority 0) (table nil supplied))
  (let* ((target (if supplied table (%current-pprint-table)))
         (rest (remove type (%pprint-table-entries target) :key (lambda (e) (car e)) :test (lambda (a b) (equal a b)))))
    (setf (%pprint-table-entries target)
          (if function (acons type (cons function priority) rest) rest))
    nil))

(defun %default-pprint (stream object) (%prin1 object stream))

(defun %pprint-dispatch (object &optional (table nil supplied))
  (let ((best nil))
    (dolist (entry (%pprint-table-entries (if supplied table (%current-pprint-table))))
      (when (and (typep object (car entry))
                 (or (null best) (> (cddr entry) (cddr best))))
        (setf best entry)))
    (if best
        (values (cadr best) t)
        (values #'%default-pprint nil))))
