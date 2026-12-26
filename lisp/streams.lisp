;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Store completed strings and partial (string . count) chunks in
;;; reverse order. SIZE excludes the current buffer. Terminal streams
;;; and printers that only send whole strings need no initial buffer.
(defstruct (%output (:constructor %open (&optional target base))
                    (:constructor %open-base-buffered
                        (&aux (buffer (make-string 16 :element-type 'base-char)) (capacity 16) (base t)))
                    (:constructor %open-buffered-slow (&aux (buffer (make-string 16)) (capacity 16)))
                    (:copier nil))
  chunks (size 0) target mid-line buffer (cursor 0) (capacity 0) base)

(defun %open-buffered ()
  (or (egcl-prim:try-stream-char :buffer-open)
      (%open-buffered-slow)))

;;; NIL denotes a live private buffer. Closed streams retain their
;;; type without retaining the destination or needing a separate flag.
(defun %output-closed (stream)
  (let ((target (%output-target stream)))
    (or (eq target :closed-string) (eq target :closed-terminal))))

(defun %output-stream-type (stream)
  (let ((target (%output-target stream)))
    (if (or (null target) (eq target :closed-string) (stringp target)) 'string-stream 'stream)))

(defun %make-string-output-stream (&key (element-type 'character))
  (case element-type
    ((character extended-char) (%open-buffered))
    ((base-char standard-char) (%open-base-buffered))
    ((nil) (%open nil :empty))
    (otherwise (error 'type-error :datum element-type :expected-type '(member character base-char standard-char extended-char nil)))))

(defun %string-output-position (stream)
  (when (%output-closed stream) (error 'stream-error :stream stream))
  (let ((target (%output-target stream)))
    (if target (length target) (+ (%output-size stream) (%output-cursor stream)))))

(defun %base-output-p (stream)
  (and (%output-p stream) (%output-base stream)))

(defun %output-string (stream length)
  (if (%output-base stream)
      (make-string length :element-type 'base-char)
      (make-string length)))

(defun %open-on-string (target &key (element-type 'character))
  (%require (and (stringp target) (array-has-fill-pointer-p target)
                 (member element-type '(character base-char standard-char extended-char nil))))
  (%open target (eq (array-element-type target) 'base-char)))

(defun %close-output (stream)
  (setf (%output-target stream)
        (if (or (null (%output-target stream))
                (eq (%output-stream-type stream) 'string-stream))
            :closed-string :closed-terminal))
  t)

(declaim (special *standard-output*))
(defun %mid-line (destination)
  (when (eq destination t) (setf destination *standard-output*))
  (when destination
    (let ((stream (%stream-endpoint destination nil)))
      (cond ((%output-p stream)
             (let ((target (%output-target stream)))
               (if (stringp target)
                   (and (plusp (length target)) (not (eql (char target (1- (length target))) #\Newline)))
                   (let ((pos (%output-cursor stream)))
                     (if (zerop pos)
                         (%output-mid-line stream)
                         (not (eql (schar (%output-buffer stream) (1- pos)) #\Newline)))))))
            ((%input-p stream) (%input-mid-line stream))
            ((%gray-stream-p stream) (not (%gray :start-line-p stream)))
            (t (some #'%mid-line (broadcast-stream-streams stream)))))))

;;; The column the next character written to DESTINATION lands in, or
;;; NIL when it is not known. Terminal streams keep the column in
;;; MID-LINE, which is NIL at the start of a line.
(defun %destination-column (destination)
  (when (eq destination t) (setf destination *standard-output*))
  (cond ((null destination) nil)
        ((stringp destination) (%text-column destination))
        (t (%stream-output-column (%stream-endpoint destination nil)))))

(defun %text-column (text)
  (let ((newline (position #\Newline text :from-end t)))
    (if newline (- (length text) newline 1) (length text))))

(defun %stream-output-column (stream)
  (cond ((%output-p stream)
         (let ((target (%output-target stream)))
           (cond ((stringp target) (%text-column target))
                 ((null target) (%private-column stream))
                 ((%pp-p target) nil)
                 (t (let ((column (%output-mid-line stream)))
                      (if (integerp column) column 0))))))
        ;; File streams keep the column in MID-LINE too.
        ((%input-p stream) (or (%input-mid-line stream) 0))
        ((%gray-stream-p stream) (%gray :line-column stream))
        (t nil)))

(defun %private-column (stream)
  (let* ((col (%output-cursor stream)) (buffer (%output-buffer stream))
         (newline (and buffer (position #\Newline buffer :end col :from-end t))))
    (if newline
        (- col newline 1)
        (dolist (chunk (%output-chunks stream) col)
          (let* ((text (if (consp chunk) (car chunk) chunk))
                 (n (if (consp chunk) (cdr chunk) (length text)))
                 (newline (position #\Newline text :end n :from-end t)))
            (if newline
                (return (+ col (- n newline 1)))
                (setf col (+ col n))))))))

;;; The MID-LINE value after writing nonempty TEXT: the column, or NIL.
(defun %column-after (column text)
  (let* ((n (length text)) (newline (position #\Newline text :from-end t))
         (next (if newline (- n newline 1) (+ (if (integerp column) column 0) n))))
    (if (eql next 0) nil next)))

(defun %fresh-line (&optional stream)
  (let ((out (if (eq stream t) *terminal-io* (or stream *standard-output*))))
    (let ((end (%stream-endpoint out nil)))
      (when (and (not (%output-p end)) (%gray-stream-p end))
        (return-from %fresh-line (if (%gray :fresh-line end) t nil))))
    (when (%mid-line out) (%terpri out) t)))

(defun %save-chunk (stream text count)
  (setf (%output-chunks stream) (cons (cons text count) (%output-chunks stream))
        (%output-size stream) (+ (%output-size stream) count)))

(defun %grow-buffer (stream needed)
  (let* ((used (%output-cursor stream))
         (twice (* 2 (%output-capacity stream)))
         (next (cond ((< twice 16) 16) ((> twice 1024) 1024) (t twice)))
         (capacity (if (< next needed) needed next))
         (buffer (%output-string stream capacity)))
    (unless (zerop used) (%save-chunk stream (%output-buffer stream) used))
    (setf (%output-buffer stream) buffer (%output-cursor stream) 0
          (%output-capacity stream) capacity)))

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
  (when (and (eq (%output-base destination) :empty) (plusp (length text)))
    (error 'type-error :datum (char text 0) :expected-type nil))
  ;; A long chunk can be retained until GET-OUTPUT-STREAM-STRING.
  ;; Check its width at the write, before publishing any chunk.
  (when (and (%output-base destination) (not (typep text 'base-string)))
    (dotimes (i (length text))
      (let ((ch (char text i)))
        (unless (typep ch 'base-char)
          (error 'type-error :datum ch :expected-type 'base-char)))))
  ;; A short completed string need not end the current buffer.
  (let ((buffer (%output-buffer destination)))
    (when buffer
      (let* ((used (%output-cursor destination)) (n (length text)) (end (+ used n)))
        (when (and (< n 16) (<= end (%output-capacity destination)))
          (%copy-into-buffer buffer used text 0 n)
          (setf (%output-cursor destination) end)
          (return-from %send nil)))))
  (let ((target (%output-target destination)))
    ;; Private streams recover the exact column from their chunks on
    ;; demand. FRESH-LINE only needs to know how the last chunk ended.
    (when (plusp (length text))
      (setf (%output-mid-line destination)
            (if target (%column-after (%output-mid-line destination) text)
                (not (eql (char text (1- (length text))) #\Newline)))))
    ;; A pretty stream records text for the logical block layout.
    (when (%pp-p target)
      (%pp-text target text)
      (return-from %send nil))
    (when (or (eq target :stdout) (eq target :stderr))
      (unless (if (eq target :stdout) (%stdout text) (%stderr text))
        (error 'stream-error :stream destination))
      (return-from %send nil))
    ;; Write through immediately, including before a non-local exit.
    (if target
        (dotimes (i (length text)) (vector-push-extend (char text i) target))
        (when (plusp (length text))
          (let ((used (%output-cursor destination)))
            (unless (zerop used)
              (%save-chunk destination (%output-buffer destination) used)
              (setf (%output-buffer destination) nil (%output-capacity destination) 0
                    (%output-cursor destination) 0))
            (setf (%output-chunks destination) (cons text (%output-chunks destination))
                  (%output-size destination) (+ (%output-size destination) (length text)))))))
  nil)

;; DEST is always a private, freshly allocated string. Keep the scalar
;; path for arrays with a fill pointer or displacement.
(defun %copy-into-buffer (dest to source from count)
  ;; Most writes fit one bounded copy. The primitive checks both spans.
  (when (egcl-prim:copy-characters dest to source from count)
    (return-from %copy-into-buffer nil))
  (let ((i 0))
    (loop while (< i count) do
      (let ((n (min 4096 (- count i))))
        (unless (egcl-prim:copy-characters dest (+ to i) source (+ from i) n)
          (dotimes (j n)
            (setf (char dest (+ to i j)) (char source (+ from i j)))))
        (incf i n)))))

(defun %drain-output-chunks (stream chunks buffer used)
  (let* ((pos (%output-size stream)) (result (%output-string stream (+ pos used))))
    (unless (zerop used) (%copy-into-buffer result pos buffer 0 used))
    (loop while chunks do
      (let* ((chunk (car chunks))
             (text (if (consp chunk) (car chunk) chunk))
             (n (if (consp chunk) (cdr chunk) (length chunk))))
        (setf pos (- pos n))
        (%copy-into-buffer result pos text 0 n)
        (setf chunks (cdr chunks))))
    (setf (%output-chunks stream) nil (%output-size stream) 0
          (%output-buffer stream) nil (%output-capacity stream) 0
          (%output-cursor stream) 0 (%output-mid-line stream) nil)
    result))

(defun %get-output-stream-string (stream)
  (%require (null (%output-target stream)))
  (when (eq (%output-base stream) :empty)
    (return-from %get-output-stream-string (make-string 0 :element-type nil)))
  (let* ((used (%output-cursor stream)) (buffer (%output-buffer stream))
         (chunks (%output-chunks stream)))
    ;; A single buffer belongs exclusively to the stream until detached.
    (unless chunks
      (when (and buffer (eq used (%output-capacity stream)))
        (setf (%output-buffer stream) nil (%output-capacity stream) 0
              (%output-cursor stream) 0)
        (return-from %get-output-stream-string buffer))
      (let ((result (or (egcl-prim:try-string-slice :slice buffer 0 used)
                        (let ((out (%output-string stream used)))
                          (%copy-into-buffer out 0 buffer 0 used)
                          out))))
        (setf (%output-cursor stream) 0)
        (return-from %get-output-stream-string result)))
    (%drain-output-chunks stream chunks buffer used)))

(defun %write-string (string &optional stream &key (start 0) end)
  (%write-string-to string stream start end))

(defun %write-string-to (string stream start end)
  ;; The caller may modify the source as soon as WRITE-STRING returns.
  (%require (stringp string))
  (let* ((limit (if end end (length string))) (n (- limit start)))
    (%require (typep start '(integer 0 4294967293)))
    (%require (typep n '(integer 0 4294967293)))
    (%require (typep (- (length string) limit) '(integer 0 4294967293)))
    ;; Keep short writes and characters in the same growing chunks.
    ;; A separately copied string would also end the current character run.
    (when (and (%output-p stream) (null (%output-target stream))
               (plusp n) (<= n 1024))
      (when (eq (%output-base stream) :empty)
        (error 'type-error :datum (char string start) :expected-type nil))
      (let ((pos (%output-cursor stream)))
        (when (> (+ pos n) (%output-capacity stream))
          (%grow-buffer stream n)
          (setf pos 0))
        (let ((buffer (%output-buffer stream)))
          (unless (egcl-prim:copy-characters buffer pos string start n)
            (%copy-into-buffer buffer pos string start n)))
        (setf (%output-cursor stream) (+ pos n))
        (return-from %write-string-to string)))
    (%send-output stream string start end))
  string)

(defun %write-line (string &optional stream &key (start 0) end)
  (%write-string-to string stream start end)
  (%terpri stream)
  string)

;; Preserve the operation and its arguments through stream wrappers. Only
;; native sinks need an owned string. START is NIL for a single character.
(defun %send-output (stream value start end)
  (let ((target (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-output*)) nil)))
    (cond ((or (%output-p target) (%input-p target))
           (%send target
                  (if start
                      (let* ((n (- (or end (length value)) start)) (copy (make-string n)))
                        (%copy-into-buffer copy 0 value start n)
                        copy)
                      (make-string 1 :initial-element value))))
          ((not (%gray-stream-p target))
           (dolist (sink (broadcast-stream-streams target))
             (%send-output sink value start end)))
          (start (%gray :write-string target value start end))
          (t (%gray :write-char target value)))))

(defun %write-char (ch &optional stream)
  (%write-char-to ch stream))

(defun %write-char-to (ch stream)
  (when (egcl-prim:try-stream-char :buffer-write stream ch) (return-from %write-char-to ch))
  (if (and (%output-p stream) (null (%output-target stream))
           (characterp ch))
      (let ((pos (%output-cursor stream)))
        (when (eq (%output-base stream) :empty)
          (error 'type-error :datum ch :expected-type nil))
        (when (eq pos (%output-capacity stream))
          (%grow-buffer stream 1)
          (setf pos 0))
        (setf (schar (%output-buffer stream) pos) ch)
        (setf (%output-cursor stream) (1+ pos)))
      (progn (%require (characterp ch)) (%send-output stream ch nil nil)))
  ch)

(defun %terpri (&optional stream)
  (%write-char #\Newline stream)
  nil)

(defun %write-octets (seq stream start limit)
  (when (< start limit)
    (when (typep seq '(simple-array (unsigned-byte 8) (*)))
      (return-from %write-octets (%send-file stream seq t start limit)))
    ;; Pack general sequences in bounded chunks. WRITE-BYTE would have
    ;; committed every preceding byte before reporting a bad element.
    (let* ((capacity (min 4096 (- limit start)))
           (buffer (make-array capacity :element-type '(unsigned-byte 8)))
           (tail (when (listp seq) (nthcdr start seq)))
           (used 0))
      (loop for i from start below limit
            for byte = (if tail (pop tail) (aref seq i)) do
        (unless (typep byte '(integer 0 255))
          (when (plusp used) (%send-file stream buffer t 0 used))
          (return-from %write-octets (write-byte byte stream)))
        (setf (aref buffer used) byte)
        (incf used)
        (when (= used capacity)
          (%send-file stream buffer t)
          (setf used 0)))
      (when (plusp used) (%send-file stream buffer t 0 used)))))

(defun %write-sequence (seq stream &key (start 0) end)
  (let ((target (if (%output-p stream) stream (%stream-endpoint stream nil))))
    (when (and (not (%output-p target)) (%gray-stream-p target))
      (%gray :write-sequence target seq start (or end (length seq)))
      (return-from %write-sequence seq))
    (setf stream target))
  (let ((limit (or end (length seq))))
    (%require (and (integerp start) (integerp limit) (<= 0 start)
                   (<= start limit) (<= limit (length seq))))
    (when (and (%input-p stream) (%input-binary stream))
      (if (eql (%input-binary stream) 1)
          (%write-octets seq stream start limit)
          (dotimes (offset (- limit start))
            (write-byte (elt seq (+ start offset)) stream)))
      (return-from %write-sequence seq))
    (if (stringp seq)
        (%write-string-to seq stream start limit)
        (let ((text (make-string (- limit start)))
              (tail (when (listp seq) (nthcdr start seq))))
          (dotimes (i (length text))
            (setf (char text i) (if tail (pop tail) (aref seq (+ i start)))))
          (%send stream text))))
  seq)

(defun %print-single (object stream escape control)
  (declare (special *print-pretty* *print-base* *print-radix*))
  (let ((destination (if (eq stream t) *terminal-io* (or stream t))))
    ;; Integer digits are fresh, unpadded text. Resolve the destination
    ;; first and leave pretty dispatch and arbitrary objects to FORMAT.
    (if (and (integerp object) (not *print-pretty*))
        (progn
          (unless (and (%output-p destination) (null (%output-target destination)))
            (%mid-line destination))
          (%send destination
                 (if *print-radix*
                     (%object-text object escape *print-base* control t)
                     (%integer-text object *print-base*))))
        (%format destination control object)))
  object)

(declaim (special *print-escape* *print-circle* *print-readably* *print-base* *print-radix*
                  *print-length* *print-level* *print-array* *print-case* *print-gensym*
                  *print-pretty* *print-right-margin* *print-lines* *print-miser-width*
                  *print-pprint-dispatch*))

(defun %princ (object &optional stream)
  (let ((*print-escape* nil) (*print-readably* nil))
    (%print-single object stream nil "~A")))

(defun %string (designator)
  (if (stringp designator) designator
      (if (characterp designator) (make-string 1 :initial-element designator)
          (progn (%require (symbolp designator)) (%text-op 1 designator nil)))))

;;; Printer entry points over FORMAT's ~S and ~A renderers. Pretty
;;; printing and the remaining *PRINT-...* controls are not modelled.
(defun %print-destination (stream)
  (if (eq stream t) *terminal-io* (or stream t)))

(defun %prin1 (object &optional stream)
  (%print-single object stream t "~S"))

(defun %print (object &optional stream)
  (let ((dest (%print-destination stream)))
    (%format dest "~%~S " object))
  object)

(defun %pprint (object &optional stream)
  (let ((*print-pretty* t) (*print-escape* t))
    (%format (%print-destination stream) "~%~S" object))
  (values))

;;; The object printer already returns a fresh string. Keep the control
;;; string for diagnostics without parsing it or copying through FORMAT.
(defun %prin1-to-string (object)
  (if *print-pretty*
      (%format-control nil "~S" (list object))
      (%object-text object t *print-base* "~S" *print-radix*)))

(defun %princ-to-string (object)
  ;; Ordinary decimal fixnums need neither printer bindings nor traversal.
  (if (and (not *print-pretty*) (typep object 'fixnum)
           (eq *print-base* 10) (null *print-radix*))
      (%integer-text object 10)
      (let ((*print-escape* nil) (*print-readably* nil))
        (if *print-pretty*
            (%format-control nil "~A" (list object))
            (%object-text object nil *print-base* "~A" *print-radix*)))))

;;; WRITE and WRITE-TO-STRING bind each printer variable from its keyword.
(defun %write (object &key (stream nil) (escape *print-escape*) (circle *print-circle*)
                      (readably *print-readably*) (base *print-base*) (radix *print-radix*)
                      (length *print-length*) (level *print-level*) (array *print-array*)
                      (case *print-case*) (gensym *print-gensym*)
                      (pretty *print-pretty*) (right-margin *print-right-margin*)
                      (lines *print-lines*) (miser-width *print-miser-width*)
                      (pprint-dispatch *print-pprint-dispatch*))
  (let ((*print-circle* circle) (*print-readably* readably)
        (*print-base* base) (*print-radix* radix) (*print-length* length)
        (*print-level* level) (*print-array* array) (*print-case* case) (*print-gensym* gensym)
        (*print-pretty* pretty) (*print-right-margin* right-margin) (*print-lines* lines)
        (*print-miser-width* miser-width) (*print-pprint-dispatch* pprint-dispatch))
    (%format (%print-destination stream) (if (or escape readably) "~S" "~A") object))
  object)

(defun %write-to-string (object &key (escape *print-escape*) (circle *print-circle*)
                                (readably *print-readably*) (base *print-base*)
                                (radix *print-radix*) (length *print-length*)
                                (level *print-level*) (array *print-array*)
                                (case *print-case*) (gensym *print-gensym*)
                                (pretty *print-pretty*) (right-margin *print-right-margin*)
                                (lines *print-lines*) (miser-width *print-miser-width*)
                                (pprint-dispatch *print-pprint-dispatch*))
  (let ((*print-circle* circle) (*print-readably* readably)
        (*print-base* base) (*print-radix* radix) (*print-length* length)
        (*print-level* level) (*print-array* array) (*print-case* case) (*print-gensym* gensym)
        (*print-pretty* pretty) (*print-right-margin* right-margin) (*print-lines* lines)
        (*print-miser-width* miser-width) (*print-pprint-dispatch* pprint-dispatch))
    (if (or escape readably) (%prin1-to-string object) (%princ-to-string object))))

;;; Output is unbuffered, so there is nothing to discard.
(defun %clear-output (&optional stream)
  (let ((out (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-output*)) nil)))
    (when (%gray-stream-p out) (%gray :clear-output out)))
  nil)

;;; Minimal environment inspection. There is no inspector or editor.
(defun %describe (object &optional stream)
  (let ((out (cond ((eq stream t) *terminal-io*) ((null stream) *standard-output*) (t stream))))
    ;; DESCRIBE-OBJECT, a generic function, once the REPL defines it.
    (if (fboundp 'describe-object)
        (funcall 'describe-object object out)
        (%format out "~&~S~%  [~A]~%" object (type-of object))))
  (values))

(defun %inspect (object) (%describe object))

(defun %room (&optional (verbosity :default))
  (let ((data (egcl-ext:memory-snapshot :histogram (eq verbosity t))))
    (%format t "~&Allocated ~D bytes, live at last major GC ~D bytes.~%"
             (getf data :allocated-bytes) (getf data :live-at-last-major-bytes))
    (when verbosity
      (%format t "Heap arenas ~D committed, ~D reserved bytes.~%"
               (getf data :arena-committed-bytes) (getf data :arena-reserved-bytes))
      (%format t "Native code ~D bytes, JIT metadata ~D bytes.~%"
               (getf data :native-code-bytes) (getf data :jit-metadata-bytes))
      (%format t "Worker stacks ~D bytes, fiber stacks ~D bytes.~%"
               (getf data :worker-stack-bytes) (getf data :fiber-stack-bytes)))
    (when (eq verbosity t)
      (%format t "Old generation by storage type (bytes)~%")
      (loop for (key bytes) on (member :old-cons-bytes data) by #'cddr
            do (%format t "  ~A  ~D~%" key bytes))))
  (values))

(defun %dribble (&optional pathname)
  (declare (ignore pathname))
  (values))

(defun %ed (&optional x)
  (declare (ignore x))
  (error "ED is not supported."))

;;; A dispatch table maps each type specifier to (FUNCTION . PRIORITY).
(defstruct (%pprint-table (:constructor %new-pprint-table ()) (:copier nil))
  (entries nil))

(declaim (special *print-pprint-dispatch*))
(defun %current-pprint-table ()
  (if (%pprint-table-p *print-pprint-dispatch*)
      *print-pprint-dispatch*
      (setf *print-pprint-dispatch* (%new-pprint-table))))

(defun %dispatch-table-p (object)
  (%pprint-table-p object))

(defun %copy-pprint-dispatch (&optional (table nil supplied))
  (let ((source (if supplied table (%current-pprint-table)))
        (copy (%new-pprint-table)))
    (when source
      (unless (%dispatch-table-p source)
        (error 'type-error :datum source :expected-type '(or null (satisfies %dispatch-table-p))))
      (setf (%pprint-table-entries copy) (copy-alist (%pprint-table-entries source))))
    copy))

(defun %set-pprint-dispatch (type function &optional (priority 0) (table nil supplied))
  (unless (realp priority) (error 'type-error :datum priority :expected-type 'real))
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
    (cond (best (values (cadr best) t))
          ;; The standard table's entries: every cons has a layout.
          ((consp object) (values #'%pp-standard-cons t))
          ((and (vectorp object) (not (stringp object)) (not (bit-vector-p object))
                *print-array* (not *print-circle*))
           (values #'%pp-vector t))
          (t (values #'%default-pprint nil)))))
