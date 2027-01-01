;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A cursor holds the string itself or a window-local octet file handle.
;;; Public string positions are relative to START.
(defstruct (%input (:constructor %input (source start cursor end)) (:copier nil))
  ;; BINARY is NIL for text or the octets per element, negative for signed.
  source start cursor end closed standard (direction :input) binary mid-line
  ;; Output files only: what CLOSE completes, or undoes on :ABORT T.
  ;; (:CREATED name), (:REPLACE final temp) or (:RENAME final temp).
  commit
  ;; A file stream's pathname, as OPEN was given it (CLHS PATHNAME).
  pathname
  ;; Character input files only: decoded characters read ahead of the
  ;; consumer, and the index of the next one to deliver.
  chars (char-index 0)
  ;; True for a character file in Latin-1: one octet per character.
  latin-1)

;;; A string source makes a string stream, a file handle a file stream.
(defun %input-stream-type (stream)
  (let ((source (%input-source stream)))
    (cond ((%input-standard stream) 'stream)
          ((stringp source) 'string-stream)
          ((integerp source) 'file-stream)
          (t 'stream))))

(defun %standard-input ()
  (let ((in (%input "" 0 0 0)))
    (setf (%input-standard in) t)
    in))

(defun %make-string-input-stream (source &optional (start 0) end)
  (%require (stringp source))
  (let ((stop (or end (length source))))
    (%require (and (typep start '(integer 0 4294967293))
                   (typep stop '(integer 0 4294967293))
                   (typep (- stop start) '(integer 0 4294967293))
                   (typep (- (length source) stop) '(integer 0 4294967293))))
    (%input source start start stop)))

(defun %close-input (stream)
  (setf (%input-closed stream) t))

(defun %check-open (stream)
  (when (%input-closed stream) (error 'stream-error :stream stream)))

(defun %gray-element (stream x errorp value)
  ;; Gray input generics report end of file as :EOF.
  (if (eq x :eof) (%eof stream errorp value) x))

(defun %nonspace-p (ch)
  (case (or (%user-terminator-p ch) ch)
    ((#\Space #\Tab #\Newline #\Return #\Page) nil)
    (otherwise t)))

(defun %gray-peek (stream kind errorp value)
  (if (null kind)
      (%gray-element stream (%gray :peek-char stream) errorp value)
      (loop
        (let ((ch (%gray :read-char stream)))
          (when (eq ch :eof) (return (%eof stream errorp value)))
          (when (or (eq kind ch)
                    (and (eq kind t) (%nonspace-p ch)))
            (%gray :unread-char stream ch)
            (return ch))))))

(defun %file-position (stream &optional position)
  (unless (%input-p stream)
    (when (%gray-stream-p stream)
      (return-from %file-position
        (if position (%gray :file-position stream position) (%gray :file-position stream))))
    (case (type-of stream)
      (broadcast-stream
       (let ((last (car (last (broadcast-stream-streams stream)))))
         (return-from %file-position (if last (%file-position last position) (if position t 0)))))
      (synonym-stream
       (return-from %file-position (%file-position (symbol-value (synonym-stream-symbol stream)) position)))
      (string-stream
       (return-from %file-position (unless position (%string-output-position stream))))
      ((echo-stream concatenated-stream two-way-stream)
       (return-from %file-position nil))))
  (%check-open stream)
  (when (%input-standard stream) (return-from %file-position nil))
  (let ((source (%input-source stream)) (width (abs (or (%input-binary stream) 1))))
    (when (integerp source)
      (return-from %file-position
        (if position
            (let ((n (case position (:start 0) (:end -1)
                           (otherwise
                            (%require (and (integerp position) (<= 0 position))) position))))
              (%unbuffer-chars stream)
              (when (%seek-input source (if (minusp n) n (* n width))) t))
            (let ((here (%seek-input source)))
              (and here (values (floor (- here (%buffered-bytes stream)) width))))))))
  (let ((start (%input-start stream)))
    (if position
        (let ((limit (- (%input-end stream) start)))
          (let ((offset (case position (:start 0) (:end limit) (otherwise position))))
            (%require (typep offset '(integer 0 4294967293)))
            (when (typep (- limit offset) '(integer 0 4294967293))
              (setf (%input-cursor stream) (+ start offset))
              t)))
        (- (%input-cursor stream) start))))

(defun %eof (stream errorp value)
  (if errorp (error 'end-of-file :stream stream) value))

(defun %available (stream)
  (when (and (%input-standard stream) (eq (%input-cursor stream) (%input-end stream)))
    (let ((line (%stdin-line)))
      ;; While other threads run, the runtime reads the line at this
      ;; thread's next park and answers -2. Yield, then ask again.
      (loop while (eql line -2)
            do (egcl-thread:thread-yield)
               (setq line (%stdin-line)))
      (unless line (error 'stream-error :stream stream))
      (when (eql line -1) (return-from %available nil))
      (setf (%input-source stream) line (%input-cursor stream) 0
            (%input-end stream) (length line))))
  (not (eq (%input-cursor stream) (%input-end stream))))

(defun %echo-p (stream) (eq (type-of stream) 'echo-stream))

;;; Echo what was consumed. A peeked character is echoed when it is read.
(defun %echo-element (stream operation kind errorp value)
  ;; PEEK-CHAR consumes and echoes skipped characters only.
  (when (and (eq operation :peek) kind)
    (loop
      (let ((ch (%peek-char nil (echo-stream-input-stream stream) nil)))
        (unless ch (return-from %echo-element (%eof stream errorp value)))
        (when (or (eq kind ch) (and (eq kind t) (%nonspace-p ch)))
          (return-from %echo-element ch))
        (%echo-element stream :char nil t nil))))
  (let* ((in (echo-stream-input-stream stream))
         (x (case operation
              (:peek (%peek-char kind in nil))
              (:byte (%read-byte in nil))
              (otherwise (%read-char in nil)))))
    (cond ((null x) (%eof stream errorp value))
          ((eq operation :peek) x)
          ((eq operation :byte) (write-byte x (echo-stream-output-stream stream)) x)
          ((%echo-replay stream nil) x)
          (t (write-char x (echo-stream-output-stream stream)) x))))

(defun %joined-element (stream operation kind errorp value)
  ;; EOF on a constituent advances the wrapper. NIL cannot be a character
  ;; or octet, so it remains distinct from the caller's EOF value.
  (when (%echo-p stream)
    (return-from %joined-element (%echo-element stream operation kind errorp value)))
  (loop for inputs = (concatenated-stream-streams stream)
        while inputs do
          (let* ((first (car inputs))
                 (x (case operation
                      (:peek (%peek-char kind first nil))
                      (:byte (%read-byte first nil))
                      (otherwise (%read-char first nil)))))
            (when x (return-from %joined-element x)))
          (%advance-input stream))
  (%eof stream errorp value))

(defun %joined-line (stream errorp value)
  (let ((out (make-string-output-stream)) (empty t))
    (loop for ch = (%read-char stream nil) do
      (cond ((null ch)
             (return (values (if empty (%eof stream errorp value)
                                 (get-output-stream-string out)) t)))
            ((eql ch #\Newline) (return (values (get-output-stream-string out) nil)))
            (t (write-char ch out) (setf empty nil))))))

;;; Up to 4096 characters of a Latin-1 file, -1 at its end, or NIL on
;;; a read error, as %FILE-CHARACTER returns UTF-8 text.
(defun %latin-1-chunk (source)
  (let* ((octets (make-array 4096 :element-type '(unsigned-byte 8)))
         (stop (%next-octet source octets 0 4096)))
    (cond ((null stop) nil)
          ((eql stop 0) -1)
          (t (let ((text (make-string stop)))
               (dotimes (i stop text)
                 (setf (char text i) (code-char (aref octets i)))))))))

(defun %file-char (stream peek errorp value)
  (let ((chars (%input-chars stream)) (i (%input-char-index stream)))
    (when chars
      (when (eq i (length chars))
        ;; Refill from the runtime's byte buffer. -2 asks for the
        ;; per-character path below.
        (let ((chunk (if (%input-latin-1 stream)
                         (%latin-1-chunk (%input-source stream))
                         (%file-character (%input-source stream) 2))))
          (cond ((stringp chunk)
                 (setf chars chunk i 0 (%input-chars stream) chunk (%input-char-index stream) 0))
                ((eql chunk -1) (return-from %file-char (%eof stream errorp value)))
                ((null chunk) (error 'stream-error :stream stream)))))
      (when (< i (length chars))
        (unless peek (setf (%input-char-index stream) (+ i 1)))
        (return-from %file-char (char chars i)))))
  (let ((n (%file-character (%input-source stream) (if peek 1 0))))
    (cond ((null n) (error 'stream-error :stream stream))
          ((eql n -1) (%eof stream errorp value))
          ((< n -1)
           ;; The decoder consumed -1 - N octets, including the lead byte.
           (let ((end (%seek-input (%input-source stream))))
             (error (%with-report (make-condition 'stream-error :stream stream)
                                  (format nil "Invalid UTF-8 in ~S~@[ at byte position ~D~]"
                                          (%input-pathname stream) (and end (+ end n 1)))))))
          (t (code-char n)))))

(defun %buffered-bytes (stream)
  ;; The encoded length of the characters read ahead of the consumer.
  (let ((chars (%input-chars stream)) (bytes 0))
    (when chars
      (if (%input-latin-1 stream)
          (setf bytes (- (length chars) (%input-char-index stream)))
          (loop for i from (%input-char-index stream) below (length chars)
                do (incf bytes (%utf-8-length (char chars i))))))
    bytes))

(defun %unbuffer-chars (stream)
  ;; Return read-ahead characters to the file so its position is the
  ;; consumer's again.
  (let ((bytes (%buffered-bytes stream)))
    (unless (eql bytes 0)
      (let ((source (%input-source stream)))
        (%seek-input source (- (%seek-input source) bytes))))
    (when (%input-chars stream)
      (setf (%input-chars stream) "" (%input-char-index stream) 0))))

(defun %file-line (stream errorp value)
  ;; Copy each buffered run up to the newline instead of single characters.
  (let ((pieces nil))
    (flet ((done (missing)
             (return-from %file-line
               (values (cond ((null pieces) (%eof stream errorp value))
                             ((null (cdr pieces)) (car pieces))
                             (t (let ((line (make-string (loop for p in pieces sum (length p))))
                                      (at 0))
                                  (dolist (p (nreverse pieces) line)
                                    (replace line p :start1 at)
                                    (incf at (length p))))))
                       missing))))
      (loop
        ;; Drain any characters already decoded by PEEK-CHAR or READ-CHAR
        ;; first. Request 3 consumes a complete UTF-8 line or leaves all
        ;; bytes in place for the ordinary chunk reader below (-2).
        (when (and (not (%input-latin-1 stream))
                   (= (%input-char-index stream) (length (%input-chars stream))))
          (let ((line (%file-character (%input-source stream) 3)))
            (cond ((stringp line)
                   (unless pieces (return-from %file-line (values line nil)))
                   (push line pieces)
                   (done nil))
                  ((eql line -1) (done t))
                  ((null line) (error 'stream-error :stream stream)))))
        (let ((ch (%file-char stream t nil nil)))
          (unless ch (done t))
          (let* ((chars (%input-chars stream)) (i (%input-char-index stream))
                 (end (if chars (length chars) 0)))
            (if (< i end)
                (let ((j i))
                  (loop while (and (< j end) (not (eql (char chars j) #\Newline))) do (incf j))
                  (push (subseq chars i j) pieces)
                  (setf (%input-char-index stream) (if (< j end) (+ j 1) j))
                  (when (< j end) (done nil)))
                (progn
                  (%file-char stream nil t nil)
                  (when (eql ch #\Newline)
                    (unless pieces (push "" pieces))
                    (done nil))
                  (push (string ch) pieces)))))))))

(defun %read-char (&optional stream (errorp t) value recursive)
  (declare (ignore recursive))
  (%read-char-from stream errorp value))

(defun %read-char-from (stream errorp value)
  (let ((ch (egcl-prim:try-stream-char :buffer-read stream)))
    (when ch (return-from %read-char-from ch)))
  (unless (%input-p stream)
    (setf stream (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-input*)) t))
    (unless (%input-p stream)
      (when (%gray-stream-p stream)
        (return-from %read-char-from (%gray-element stream (%gray :read-char stream) errorp value)))
      (return-from %read-char-from (%joined-element stream :char nil errorp value))))
  ;; Only files have a NIL end. String and terminal buffers always
  ;; contain input characters, and only need a refill at the boundary.
  (let ((end (%input-end stream)))
    (unless end
      ;; A character input file with decoded characters in hand: deliver
      ;; the next one directly. Only open character input files have CHARS.
      (let ((chars (%input-chars stream)) (i (%input-char-index stream)))
        (when (and chars (< i (length chars)) (not (%input-closed stream)))
          (setf (%input-char-index stream) (+ i 1))
          (return-from %read-char-from (char chars i))))
      (%check-character-input stream)
      (return-from %read-char-from (%file-char stream nil errorp value)))
    (when (%input-closed stream) (error 'stream-error :stream stream))
    (let ((i (%input-cursor stream)))
      (when (eq i end)
        (unless (%available stream) (return-from %read-char-from (%eof stream errorp value)))
        (setf i (%input-cursor stream)))
      (let ((ch (char (%input-source stream) i)))
        (setf (%input-cursor stream) (+ i 1))
        ch))))

(defun %peek-file-char (stream kind errorp value)
  (loop
    (let ((ch (%file-char stream t errorp nil)))
      (unless ch (return value))
      (when (or (null kind) (eq kind ch)
                (and (eq kind t) (%nonspace-p ch)))
        (return ch))
      (%file-char stream nil t nil))))

(defun %peek-char (&optional kind stream (errorp t) value recursive)
  (declare (ignore recursive))
  (%peek-char-from kind stream errorp value))

(defun %peek-nonspace-from (stream errorp value)
  (let ((ch (egcl-prim:try-stream-char :buffer-nonspace stream)))
    (when (and ch (%nonspace-p ch)) (return-from %peek-nonspace-from ch)))
  (%peek-char-from t stream errorp value))

(defun %peek-char-from (kind stream errorp value)
  (let ((ch (egcl-prim:try-stream-char :buffer-peek stream)))
    (when (and ch (or (null kind) (eq kind ch)
                      (and (eq kind t) (%nonspace-p ch))))
      (return-from %peek-char-from ch)))
  (unless (%input-p stream)
    (setf stream (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-input*)) t))
    (unless (%input-p stream)
      (when (%gray-stream-p stream)
        (return-from %peek-char-from (%gray-peek stream kind errorp value)))
      (return-from %peek-char-from (%joined-element stream :peek kind errorp value))))
  (let ((end (%input-end stream)))
    (if end (when (%input-closed stream) (error 'stream-error :stream stream)) (%check-character-input stream))
    (%require (or (null kind) (eq kind t) (characterp kind)))
    (unless end
      (return-from %peek-char-from (%peek-file-char stream kind errorp value)))
    ;; Refilling a terminal replaces the source and resets both offsets.
    (let ((i (%input-cursor stream)))
      (loop
        (when (eq i end)
          (unless (%available stream) (return-from %peek-char-from (%eof stream errorp value)))
          (setf i (%input-cursor stream) end (%input-end stream)))
        (let ((ch (char (%input-source stream) i)))
          (when (or (null kind) (eq kind ch)
                    (and (eq kind t) (%nonspace-p ch)))
            (return-from %peek-char-from ch))
          (incf i)
          (setf (%input-cursor stream) i))))))

(defun %read-line (&optional stream (errorp t) value recursive)
  (declare (ignore recursive))
  (unless (%input-p stream)
    (setf stream (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-input*)) t))
    (unless (%input-p stream)
      (when (%gray-stream-p stream)
        (return-from %read-line
          (multiple-value-bind (line missing) (%gray :read-line stream)
            (if (and missing (eql (length line) 0))
                (values (%eof stream errorp value) t)
                (values line missing)))))
      (return-from %read-line (%joined-line stream errorp value))))
  (%check-character-input stream)
  (when (integerp (%input-source stream))
    (return-from %read-line
      (if (%input-chars stream) (%file-line stream errorp value) (%joined-line stream errorp value))))
  (unless (%available stream) (return-from %read-line (values (%eof stream errorp value) t)))
  (let* ((start (%input-cursor stream)) (end (%input-end stream))
         (source (%input-source stream)) (i start))
    (loop while (and (not (eq i end)) (not (eq (char source i) #\Newline))) do (incf i))
    (let ((line (make-string (- i start))))
      (replace line source :start2 start :end2 i)
      (setf (%input-cursor stream) (if (eq i end) i (+ i 1)))
      (values line (eq i end)))))

(defun %check-character-input (stream)
  (%check-open stream)
  (when (or (%input-binary stream) (eq (%input-direction stream) :output))
    (error 'stream-error :stream stream)))

;;; File positions count elements. Upgrade integer elements to whole
;;; octets and use little-endian order for multi-octet values.
(defun %binary-width (type)
  (cond ((member type '(:default character base-char)) nil)
        ((or (eq type 'bit) (eq type 'unsigned-byte) (equal type '(unsigned-byte 8))) 1)
        ((member type '((unsigned-byte) (unsigned-byte *)) :test #'equal) 1)
        ((member type '(signed-byte (signed-byte) (signed-byte *)) :test #'equal) -1)
        ((and (consp type) (member (car type) '(unsigned-byte signed-byte))
              (consp (cdr type)) (null (cddr type))
              (typep (second type) '(integer 1 *)))
         (let ((width (ceiling (second type) 8)))
           (if (eq (car type) 'signed-byte) (- width) width)))
        ;; Other integer designators get the smallest supported storage
        ;; class that covers the entire type, including disjoint ranges.
        ((subtypep type '(unsigned-byte 8)) 1)
        ((subtypep type '(signed-byte 8)) -1)
        ((subtypep type 'integer)
         (loop for width in '(2 4 8 16)
               when (subtypep type (list 'unsigned-byte (* width 8))) return width
               when (subtypep type (list 'signed-byte (* width 8))) return (- width)))))

;;; :UTF-8, :LATIN-1, or NIL for an external format EGCL lacks. :DEFAULT
;;; is EGCL-EXT:*DEFAULT-EXTERNAL-FORMAT* (port-extensions.lisp).
(defun %file-encoding (format)
  (when (eq format :default)
    (setf format (if (boundp 'egcl-ext:*default-external-format*)
                     (symbol-value 'egcl-ext:*default-external-format*)
                     :utf-8)))
  (case format
    ((:default :utf-8 :utf8) :utf-8)
    ((:latin-1 :latin1 :iso-8859-1 :iso8859-1) :latin-1)))

(defun %open (file &key (direction :input) (element-type :default)
                   (external-format :default)
                   (if-exists (if (and (member direction '(:output :io))
                                       (eq (pathname-version file) :newest))
                                  :new-version :error))
                   (if-does-not-exist
                     (cond ((eq direction :probe) nil)
                           ((or (eq direction :input) (member if-exists '(:append :overwrite))) :error)
                           (t :create))))
  (when (eq direction :probe)
    ;; A closed stream naming the file (CLHS OPEN :PROBE).
    (let ((path (pathname file)))
      (unless (probe-file path)
        (case if-does-not-exist
          ((nil) (return-from %open nil))
          (:create (%close (%open path :direction :output :if-exists :append :if-does-not-exist :create)))
          (t (error 'file-error :pathname path))))
      (let ((stream (%input 0 0 0 nil)))
        (setf (%input-direction stream) :probe (%input-pathname stream) path
              (%input-closed stream) t)
        (return-from %open stream))))
  (let* ((path (pathname file)) (name (%physical-filename path))
         (binary (%binary-width element-type))
         (encoding (%file-encoding external-format))
         (input (eq direction :input)))
    (unless encoding
      (error (%with-report (make-condition 'file-error :pathname path)
                           (format nil "Unsupported external format ~S for ~S" external-format path))))
    (unless (and (or binary (member element-type '(:default character base-char)))
                 ;; Latin-1 reads through the character buffer, which only
                 ;; :INPUT streams have, or writes octets.
                 (or binary (eq encoding :utf-8)
                     (member direction '(:input :output)))
                 (member if-does-not-exist '(nil :error :create))
                 (or input
                     (and (member direction '(:output :io))
                          (member if-exists '(nil :error :append :supersede :overwrite
                                              :rename :rename-and-delete :new-version)))))
      (error 'file-error :pathname path))
    (when (and (not input) (%embedded-entry name)) (error 'file-error :pathname path))
    ;; CLOSE :ABORT T must leave the file system as it was (CLHS CLOSE):
    ;; a file the stream created is deleted, and a file it would replace
    ;; survives. So a replacing output goes to a temporary file in the same
    ;; directory, renamed over the target only when the stream closes
    ;; normally. :APPEND and :OVERWRITE change the file in place.
    (let* ((existed (and (not input) (probe-file path) t))
           (create (eq if-does-not-exist :create))
           (replace (and existed (member if-exists '(:supersede :rename :rename-and-delete :new-version))))
           (temp (and replace (format nil "~A.egcl-~D-~D" name (get-universal-time) (random 1000000000))))
           (handle
             (cond (input (%open-input (or (second (%embedded-entry name)) name)))
                   ((and (not existed) (not create)) -1)
                   ((and existed (member if-exists '(nil :error)))
                    (if if-exists (error 'file-error :pathname path) (return-from %open nil)))
                   (t (%open-output (or temp name)
                        (cond (replace 2)
                              ((eq if-exists :append) (if create 1 4))
                              ((eq if-exists :overwrite) (if create 3 5))
                              (t 0))
                        (if (eq direction :io) 1 0))))))
      ;; Only create on an actual absence. Exclusive creation preserves a
      ;; file that another process may have created between the two opens.
      (when (and input create (eql handle -1))
        (let ((new (%open-output name 0 0)))
          (unless (and new (or (eql new -1) (%release-input new)))
            (error 'file-error :pathname path)))
        (setf handle (%open-input name)))
      (when (and (eql handle -1) (null (if (or input (not create)) if-does-not-exist if-exists)))
        (return-from %open nil))
      (when (or (null handle) (eql handle -1)) (error 'file-error :pathname path))
      (let ((stream (%input handle 0 0 nil)))
        (setf (%input-direction stream) direction (%input-binary stream) binary
              (%input-pathname stream) path
              (%input-chars stream) (and input (not binary) "")
              (%input-latin-1 stream) (and (not binary) (eq encoding :latin-1))
              (%input-commit stream)
              (cond (input nil)
                    (replace (list (if (eq if-exists :rename) :rename :replace) name temp))
                    ((not existed) (list :created name))))
        stream))))

;;; The pathname of a file stream, or NIL. PATHNAME and TRUENAME reach this
;;; through EGCL::FILE-STREAM-PATHNAME, since they live in another library.
(defun %file-stream-pathname (stream)
  (and (%input-p stream) (%input-pathname stream)))

(defun %latin-1-octets (text start end)
  (let* ((start (or start 0)) (end (or end (length text)))
         (octets (make-array (- end start) :element-type '(unsigned-byte 8))))
    (loop for i from start below end
          for code = (char-code (char text i)) do
            (when (> code 255)
              (error "Character ~S cannot be written in Latin-1" (char text i)))
            (setf (aref octets (- i start)) code))
    octets))

(defun %send-file (stream data binary &optional start end)
  (%check-open stream)
  (let ((octets (and (not binary) (%input-latin-1 stream) (%latin-1-octets data start end))))
    (unless (and (not (eq (%input-direction stream) :input))
                 (eq (null binary) (null (%input-binary stream)))
                 (cond (octets (%file-write (%input-source stream) octets))
                       (start (%file-write (%input-source stream) data start end))
                       (t (%file-write (%input-source stream) data))))
      (error 'stream-error :stream stream)))
  (when (and (not binary) (plusp (length data)))
    ;; The column, or NIL at the start of a line, as for terminal streams.
    (let* ((n (length data)) (newline (position #\Newline data :from-end t))
           (column (if newline (- n newline 1) (+ (or (%input-mid-line stream) 0) n))))
      (setf (%input-mid-line stream) (if (eql column 0) nil column)))))

(defun %write-byte (byte stream)
  (let ((out (%stream-endpoint stream nil)))
    (when (%gray-stream-p out)
      (%gray :write-byte out byte)
      (return-from %write-byte byte))
    (let ((width (and (%input-p out) (%input-binary out))))
      (unless width (error 'stream-error :stream out))
      (cond ((eql width 1)
             (%require (typep byte '(integer 0 255)))
             (%send-file out byte t))
            (t
             (unless (and (integerp byte)
                          (if (minusp width)
                              (< (integer-length byte) (* 8 (- width)))
                              (and (not (minusp byte)) (<= (integer-length byte) (* 8 width)))))
               (error 'type-error :datum byte :expected-type (%stream-element-type out)))
             (dotimes (i (abs width))
               (%send-file out (ldb (byte 8 (* i 8)) byte) t))))))
  byte)

(defun %close (stream &key abort)
  (unless (%input-p stream) (return-from %close (%close-wrapper stream)))
  (unless (%input-closed stream)
    (let ((source (%input-source stream)) (commit (%input-commit stream)))
      (when (integerp source)
        (unless (%release-input source) (error 'stream-error :stream stream)))
      (%close-input stream)
      (setf (%input-commit stream) nil)
      (%finish-output-file commit abort)))
  t)

;;; Complete or undo what opening an output file began. The file
;;; operations are called through their symbols: units built without the
;;; pathname library link this stream code but never open output files.
;;; A normal close
;;; renames a replacement into place, keeping the old file as NAME.bak
;;; for :RENAME; an abort removes whatever the stream created.
(defun %finish-output-file (commit abort)
  (let ((kind (first commit)) (name (second commit)) (temp (third commit)))
    (cond ((null commit))
          (abort (funcall '%unlink-physical (if (eq kind :created) name temp)))
          ((eq kind :replace)
           (unless (funcall '%rename-physical temp name) (error 'file-error :pathname name)))
          ((eq kind :rename)
           (funcall '%rename-physical name (concatenate 'string name ".bak"))
           (unless (funcall '%rename-physical temp name) (error 'file-error :pathname name))))))

(defun %read-byte (stream &optional (errorp t) value)
  (unless (%input-p stream) (setf stream (%stream-endpoint stream t)))
  (when (%gray-stream-p stream)
    (return-from %read-byte (%gray-element stream (%gray :read-byte stream) errorp value)))
  (unless (%input-p stream)
    (return-from %read-byte (%joined-element stream :byte nil errorp value)))
  (%check-open stream)
  (let* ((source (%input-source stream)) (width (%input-binary stream))
         (octet (and width (not (eq (%input-direction stream) :output)) (%next-octet source))))
    (cond ((null octet) (error 'stream-error :stream stream))
          ((eql octet -1) (%eof stream errorp value))
          ((eql width 1) octet)
          (t
           (let ((result octet) (bits (* 8 (abs width))))
             (loop for shift from 8 below bits by 8 do
               (let ((next (%next-octet source)))
                 (when (or (null next) (eql next -1)) (error 'stream-error :stream stream))
                 (setf result (logior result (ash next shift)))))
             (if (and (minusp width) (logbitp (1- bits) result))
                 (- result (ash 1 bits))
                 result))))))

(defun %read-sequence (seq stream &key (start 0) end)
  (unless (%input-p stream) (setf stream (%stream-endpoint stream t)))
  (when (%gray-stream-p stream)
    (return-from %read-sequence
      (%gray :read-sequence stream seq start (or end (length seq)))))
  (when (%input-p stream) (%check-open stream))
  (let* ((n (length seq)) (limit (or end n)) (i start)
         (octets (and (%input-p stream) (%input-binary stream)))
         (tail nil))
    (unless (and (integerp start) (<= 0 start) (<= start n))
      (error 'type-error :datum start :expected-type (list 'integer 0 n)))
    (unless (and (integerp limit) (<= start limit) (<= limit n))
      (error 'type-error :datum limit :expected-type (list 'integer start n)))
    (when (and (not (%input-p stream)) (%echo-p stream))
      (let ((binary (subtypep (stream-element-type (echo-stream-input-stream stream)) 'integer)))
        (loop while (< i limit) do
          (let ((x (if binary (%read-byte stream nil) (%read-char stream nil))))
            (unless x (return-from %read-sequence i))
            (if (listp seq) (setf (nth i seq) x) (setf (aref seq i) x))
            (setf i (+ i 1)))))
      (return-from %read-sequence i))
    (unless (%input-p stream)
      (loop while (< i limit) for inputs = (concatenated-stream-streams stream)
            while inputs do
              (setf i (%read-sequence seq (car inputs) :start i :end limit))
              (when (< i limit) (%advance-input stream)))
      (return-from %read-sequence i))
    (when (and (eql octets 1) (< start limit) (not (eq (%input-direction stream) :output)))
      (multiple-value-bind (storage offset) (%octet-window seq limit)
        (when storage
          (let ((stop (%next-octet (%input-source stream) storage
                                   (+ offset start) (+ offset limit))))
            (unless stop (error 'stream-error :stream stream))
            (return-from %read-sequence (- stop offset))))))
    (when (listp seq) (setf tail (nthcdr start seq)))
    (dotimes (offset (- limit start))
      (let ((x (if octets (%read-byte stream nil) (%read-char stream nil))))
        (unless x (return-from %read-sequence (+ start offset)))
        (if tail
            (setf (car tail) x tail (cdr tail))
            (setf (aref seq (+ start offset)) x))))
    limit))

;;; Character pushback, readiness and stream properties. File streams
;;; step back over the UTF-8 encoding of the unread character.
(defun %input-endpoint (stream)
  (if (%input-p stream) stream
      (%stream-endpoint (if (eq stream t) *terminal-io* (or stream *standard-input*)) t)))

(defun %utf-8-length (ch)
  (let ((code (char-code ch)))
    (cond ((< code 128) 1) ((< code 2048) 2) ((< code 65536) 3) (t 4))))

(defun %unread-char (ch &optional stream)
  (let ((in (%input-endpoint stream)))
    (unless (%input-p in)
      (return-from %unread-char
        (if (%gray-stream-p in)
            (progn (%gray :unread-char in ch) nil)
            (if (%echo-p in)
                (prog1 (%unread-char ch (echo-stream-input-stream in))
                  (%echo-replay in t))
                (%unread-char ch (car (concatenated-stream-streams in)))))))
    (let ((source (%input-source in)))
      (%check-character-input in)
      (if (integerp source)
          (let ((i (%input-char-index in)))
            (if (and (%input-chars in) (< 0 i))
                (setf (%input-char-index in) (- i 1))
                (progn (%unbuffer-chars in)
                       (%seek-input source (- (%seek-input source)
                                              (if (%input-latin-1 in) 1 (%utf-8-length ch)))))))
          (progn
            (%require (< (%input-start in) (%input-cursor in)))
            (setf (%input-cursor in) (- (%input-cursor in) 1))))
      nil)))

;;; Refill standard input with what is ready without waiting: :READY,
;;; :EOF, or NIL while no whole character has arrived.
(defun %stdin-ready (in)
  (if (not (eq (%input-cursor in) (%input-end in)))
      :ready
      (let ((line (%stdin-line t)))
        (cond ((stringp line)
               (setf (%input-source in) line (%input-cursor in) 0 (%input-end in) (length line))
               :ready)
              ((eql line -1) :eof)
              ((eql line -3) nil)
              (t (error 'stream-error :stream in))))))

(defun %listen (&optional stream)
  (let ((in (%input-endpoint stream)))
    (cond ((%gray-stream-p in) (if (%gray :listen in) t nil))
          ((and (not (%input-p in)) (%echo-p in)) (%listen (echo-stream-input-stream in)))
          ((not (%input-p in))
           ;; Advance only past sources known to have reached EOF.
           ;; A live terminal with no input ready still owns the next read.
           (loop for inputs = (concatenated-stream-streams in)
                 while inputs for first = (car inputs)
                 do (when (%listen first) (return t))
                    (unless (and (%input-p first) (not (%input-standard first)))
                      (return nil))
                    (%advance-input in)))
          ((%input-standard in) (eq (%stdin-ready in) :ready))
          ((integerp (%input-source in))
           (if (%file-char in t nil nil) t nil))
          (t (not (eq (%input-cursor in) (%input-end in)))))))

(defun %read-char-no-hang (&optional stream (errorp t) value recursive)
  (declare (ignore recursive))
  (let ((in (%input-endpoint stream)))
    (when (%gray-stream-p in)
      (return-from %read-char-no-hang
        (%gray-element in (%gray :read-char-no-hang in) errorp value)))
    (if (and (%input-p in) (%input-standard in))
        (case (%stdin-ready in)
          (:ready (%read-char in errorp value))
          (:eof (%eof in errorp value))
          (t nil))
        (%read-char in errorp value))))

(defun %clear-input (&optional stream)
  (let ((in (%input-endpoint stream)))
    (when (%gray-stream-p in) (%gray :clear-input in))
    (when (and (%input-p in) (%input-standard in))
      (setf (%input-cursor in) (%input-end in)))
    nil))

(defun %file-length (stream)
  (unless (%input-p stream)
    (case (type-of stream)
      (broadcast-stream
       (let ((last (car (last (broadcast-stream-streams stream)))))
         (return-from %file-length (if last (%file-length last) 0))))
      (synonym-stream
       (return-from %file-length (%file-length (symbol-value (synonym-stream-symbol stream)))))))
  (unless (and (%input-p stream) (integerp (%input-source stream)))
    (error 'type-error :datum stream :expected-type 'file-stream))
  (%check-open stream)
  (let* ((source (%input-source stream)) (here (%seek-input source))
         (end (%seek-input source -1)))
    (%seek-input source here)
    (and end (values (floor end (abs (or (%input-binary stream) 1)))))))

(defun %stream-element-type (stream)
  (unless (streamp stream) (error 'type-error :datum stream :expected-type 'stream))
  (when (%gray-stream-p stream)
    (return-from %stream-element-type (%gray :element-type stream)))
  (let ((width (and (%input-p stream) (%input-binary stream))))
    (cond ((eq (%base-output-p stream) :empty) nil)
          ((%base-output-p stream) 'base-char)
          ((null width) 'character)
          ((eql width 1) '(unsigned-byte 8))
          (t (list (if (minusp width) 'signed-byte 'unsigned-byte) (* 8 (abs width)))))))

(defun %interactive-stream-p (stream)
  (unless (streamp stream) (error 'type-error :datum stream :expected-type 'stream))
  (let ((in (if (%input-p stream) stream nil)))
    ;; Standard input is interactive only when it is a terminal.
    (and (%input-p in) (%input-standard in) (%tty-input) t)))

;;; Ask on *QUERY-IO* until the reply starts with an accepted answer.
(defun %ask (control args yes no)
  (loop while t do
    (when control
      (fresh-line *query-io*)
      (apply #'format *query-io* control args)
      (write-string (if (equal yes "yes") " (yes or no) " " (y or n) ") *query-io*))
    (let ((reply (string-trim " " (read-line *query-io*))))
      (cond ((string-equal reply yes) (return-from %ask t))
            ((string-equal reply no) (return-from %ask nil))
            ((and (equal yes "y") (< 0 (length reply)))
             (cond ((char-equal (char reply 0) #\y) (return-from %ask t))
                   ((char-equal (char reply 0) #\n) (return-from %ask nil))))))
    (format *query-io* "Please answer ~A or ~A.~%" yes no)))

(defun %y-or-n-p (&optional control &rest args) (%ask control args "y" "n"))
(defun %yes-or-no-p (&optional control &rest args) (%ask control args "yes" "no"))

;;; Files are UTF-8 without a byte order mark, or Latin-1.
(defun %file-string-length (stream object)
  (when (eq (type-of stream) 'broadcast-stream)
    (let ((last (car (last (broadcast-stream-streams stream)))))
      (return-from %file-string-length (if last (%file-string-length last object) 1))))
  (when (and (%input-p stream) (%input-latin-1 stream))
    (return-from %file-string-length
      (if (characterp object)
          (and (< (char-code object) 256) 1)
          (and (every (lambda (ch) (< (char-code ch) 256)) object) (length object)))))
  (if (characterp object)
      (%utf-8-length object)
      (let ((n 0))
        (dotimes (i (length object) n)
          (setf n (+ n (%utf-8-length (char object i))))))))

(defun %stream-external-format (stream)
  (when (eq (type-of stream) 'broadcast-stream)
    (let ((last (car (last (broadcast-stream-streams stream)))))
      (return-from %stream-external-format (if last (%stream-external-format last) :default))))
  (if (and (%input-p stream) (%input-latin-1 stream)) :latin-1 :utf-8))
