;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Text encodings, and the _codecs module CPython's codecs.py and its
;;; encodings package are built on.
;;;
;;; UTF-8, UTF-16, UTF-32, ASCII and Latin-1 are done here. Any other
;;; encoding goes through the codec registry, which the encodings
;;; package of an installed CPython library fills in.
;;;
;;; EGCL characters cannot be lone surrogates, so the surrogateescape
;;; handler keeps an undecodable byte as the character of the same
;;; number and writes characters below 256 back as single bytes.

(defun codec-name (name)
  "NAME in the form the registry uses: lower case, _ for - and space."
  (map 'string (lambda (c) (if (find c "- ") #\_ (char-downcase c))) (py-str name)))

(defun builtin-codec (name)
  (let ((n (codec-name name)))
    (cond ((member n '("utf_8" "utf8" "u8" "cp65001") :test #'string=) :utf-8)
          ((member n '("ascii" "us_ascii" "646") :test #'string=) :ascii)
          ((member n '("latin_1" "latin1" "iso_8859_1" "iso8859_1" "8859" "l1" "latin") :test #'string=)
           :latin-1)
          ((member n '("utf_16" "utf16" "u16") :test #'string=) :utf-16)
          ((member n '("utf_16_le" "utf_16le") :test #'string=) :utf-16-le)
          ((member n '("utf_16_be" "utf_16be") :test #'string=) :utf-16-be)
          ((member n '("utf_32" "utf32" "u32") :test #'string=) :utf-32)
          ((member n '("utf_32_le" "utf_32le") :test #'string=) :utf-32-le)
          ((member n '("utf_32_be" "utf_32be") :test #'string=) :utf-32-be)
          (t nil))))

(defun codec-label (codec)
  (ecase codec
    (:utf-8 "utf-8") (:ascii "ascii") (:latin-1 "latin-1")
    (:utf-16 "utf-16") (:utf-16-le "utf-16-le") (:utf-16-be "utf-16-be")
    (:utf-32 "utf-32") (:utf-32-le "utf-32-le") (:utf-32-be "utf-32-be")))

(defun unicode-error (class codec object start end reason)
  (let ((e (make-exception class)))
    (setf (py-exception-args e) (vector (codec-label codec) object start end reason))
    (raise e)))

(defun error-handler (errors)
  (let ((name (if errors (py-str errors) "strict")))
    (cond ((string= name "strict") :strict)
          ((string= name "ignore") :ignore)
          ((string= name "replace") :replace)
          ((string= name "surrogateescape") :escape)
          ((string= name "surrogatepass") :pass)
          ((string= name "backslashreplace") :backslash)
          ((string= name "xmlcharrefreplace") :xml)
          ((string= name "namereplace") :backslash)
          (t (py-error "LookupError" "unknown error handler name '~A'" name)))))

;;; Encoding

(defun encode-text (text encoding &optional errors)
  "TEXT as bytes in a builtin ENCODING (a keyword)."
  (let ((out (make-array (+ 8 (length text)) :element-type '(unsigned-byte 8) :adjustable t :fill-pointer 0))
        (handler (error-handler errors)))
    (labels ((emit (b) (vector-push-extend b out))
             (word (code size big)
               (dotimes (i size)
                 (emit (ldb (byte 8 (* 8 (if big (- size 1 i) i))) code))))
             (fail (i limit reason)
               ;; A character the encoding has no bytes for.
               (let ((code (char-code (char text i))))
                 (ecase handler
                   (:strict (unicode-error "UnicodeEncodeError" encoding text i (1+ i)
                                           (or reason (format nil "ordinal not in range(~D)" limit))))
                   (:ignore)
                   (:replace (emit 63))
                   ((:escape :pass)
                    (if (< code 256) (emit code)
                        (unicode-error "UnicodeEncodeError" encoding text i (1+ i)
                                       (or reason (format nil "ordinal not in range(~D)" limit)))))
                   (:backslash
                    (loop for c across (cond ((< code 256) (format nil "\\x~(~2,'0X~)" code))
                                             ((< code 65536) (format nil "\\u~(~4,'0X~)" code))
                                             (t (format nil "\\U~(~8,'0X~)" code)))
                          do (emit (char-code c))))
                   (:xml (loop for c across (format nil "&#~D;" code) do (emit (char-code c))))))))
      (ecase encoding
        (:utf-8
         (dotimes (i (length text))
           (let ((c (char-code (char text i))))
             (cond ((< c #x80) (emit c))
                   ((< c #x800) (emit (logior #xC0 (ash c -6))) (emit (logior #x80 (logand c #x3F))))
                   ((< c #x10000)
                    (emit (logior #xE0 (ash c -12)))
                    (emit (logior #x80 (logand (ash c -6) #x3F)))
                    (emit (logior #x80 (logand c #x3F))))
                   (t (emit (logior #xF0 (ash c -18)))
                      (emit (logior #x80 (logand (ash c -12) #x3F)))
                      (emit (logior #x80 (logand (ash c -6) #x3F)))
                      (emit (logior #x80 (logand c #x3F))))))))
        ((:ascii :latin-1)
         (let ((limit (if (eq encoding :ascii) 128 256)))
           (dotimes (i (length text))
             (let ((c (char-code (char text i))))
               (if (< c limit) (emit c) (fail i limit nil))))))
        ((:utf-16 :utf-16-le :utf-16-be)
         (let ((big (eq encoding :utf-16-be)))
           (when (eq encoding :utf-16) (word #xFEFF 2 nil))
           (dotimes (i (length text))
             (let ((c (char-code (char text i))))
               (if (< c #x10000)
                   (word c 2 big)
                   (let ((v (- c #x10000)))
                     (word (+ #xD800 (ash v -10)) 2 big)
                     (word (+ #xDC00 (logand v #x3FF)) 2 big)))))))
        ((:utf-32 :utf-32-le :utf-32-be)
         (let ((big (eq encoding :utf-32-be)))
           (when (eq encoding :utf-32) (word #xFEFF 4 nil))
           (dotimes (i (length text))
             (word (char-code (char text i)) 4 big))))))
    (coerce out '(simple-array (unsigned-byte 8) (*)))))

;;; Decoding

(defun decode-octets (octets encoding &optional errors (final t))
  "The text OCTETS spell in a builtin ENCODING, and how many octets were
used. When FINAL is false, a sequence cut short at the end is left."
  (let* ((n (length octets)) (i 0)
         (out (make-array (+ 8 n) :element-type 'character :adjustable t :fill-pointer 0))
         (handler (error-handler errors)))
    (labels ((emit (code) (vector-push-extend (code-char code) out))
             (bad (start end reason)
               ;; Report or repair the bytes from START to END.
               (ecase handler
                 (:strict (unicode-error "UnicodeDecodeError" encoding
                                         (coerce octets '(simple-array (unsigned-byte 8) (*)))
                                         start end reason))
                 (:ignore)
                 (:replace (emit #xFFFD))
                 ((:escape :pass) (loop for j from start below end do (emit (aref octets j))))
                 ((:backslash :xml)
                  (loop for j from start below end
                        do (loop for c across (format nil "\\x~(~2,'0X~)" (aref octets j))
                                 do (emit (char-code c))))))
               (setf i end))
             (unit (at size big)
               (let ((v 0))
                 (dotimes (j size v)
                   (setf v (logior v (ash (aref octets (+ at j)) (* 8 (if big (- size 1 j) j)))))))))
      (ecase encoding
        (:utf-8
         (loop while (< i n) do
           (let ((b (aref octets i)))
             (cond
               ((< b #x80) (emit b) (incf i))
               ((or (< b #xC2) (> b #xF4)) (bad i (1+ i) "invalid start byte"))
               (t
                (let* ((need (cond ((< b #xE0) 1) ((< b #xF0) 2) (t 3)))
                       (code (logand b (cond ((= need 1) #x1F) ((= need 2) #x0F) (t #x07))))
                       (j 1) (ok t))
                  (loop while (and ok (<= j need) (< (+ i j) n))
                        do (let ((c (aref octets (+ i j))))
                             (if (and (= (logand c #xC0) #x80)
                                      ;; The first continuation byte limits the range.
                                      (or (/= j 1)
                                          (and (not (and (= b #xE0) (< c #xA0)))
                                               (not (and (= b #xED) (> c #x9F)))
                                               (not (and (= b #xF0) (< c #x90)))
                                               (not (and (= b #xF4) (> c #x8F))))))
                                 (progn (setf code (logior (ash code 6) (logand c #x3F))) (incf j))
                                 (setf ok nil))))
                  (cond ((not ok) (bad i (+ i j) (if (= j 1) "invalid start byte" "invalid continuation byte")))
                        ((<= j need)        ; the input ends inside the sequence
                         (if final
                             (bad i n "unexpected end of data")
                             (return)))
                        (t (emit code) (incf i (1+ need))))))))))
        (:ascii
         (loop while (< i n) do
           (let ((b (aref octets i)))
             (if (< b 128) (progn (emit b) (incf i)) (bad i (1+ i) "ordinal not in range(128)")))))
        (:latin-1
         (loop while (< i n) do (emit (aref octets i)) (incf i)))
        ((:utf-16 :utf-16-le :utf-16-be)
         (let ((big (eq encoding :utf-16-be)))
           (when (and (eq encoding :utf-16) (>= n 2))
             (cond ((= (unit 0 2 nil) #xFEFF) (setf i 2))
                   ((= (unit 0 2 t) #xFEFF) (setf i 2 big t))))
           (loop while (< i n) do
             (cond ((< (- n i) 2) (if final (bad i n "truncated data") (return)))
                   (t (let ((u (unit i 2 big)))
                        (cond ((<= #xD800 u #xDBFF)
                               (cond ((< (- n i) 4) (if final (bad i n "unexpected end of data") (return)))
                                     (t (let ((low (unit (+ i 2) 2 big)))
                                          (if (<= #xDC00 low #xDFFF)
                                              (progn (emit (+ #x10000 (ash (- u #xD800) 10) (- low #xDC00)))
                                                     (incf i 4))
                                              (bad i (+ i 2) "illegal UTF-16 surrogate"))))))
                              ((<= #xDC00 u #xDFFF) (bad i (+ i 2) "illegal encoding"))
                              (t (emit u) (incf i 2)))))))))
        ((:utf-32 :utf-32-le :utf-32-be)
         (let ((big (eq encoding :utf-32-be)))
           (when (and (eq encoding :utf-32) (>= n 4))
             (cond ((= (unit 0 4 nil) #xFEFF) (setf i 4))
                   ((= (unit 0 4 t) #xFEFF) (setf i 4 big t))))
           (loop while (< i n) do
             (cond ((< (- n i) 4) (if final (bad i n "truncated data") (return)))
                   (t (let ((u (unit i 4 big)))
                        (if (or (> u #x10FFFF) (<= #xD800 u #xDFFF))
                            (bad i (+ i 4) "code point not in range(0x110000)")
                            (progn (emit u) (incf i 4)))))))))))
    (values (coerce out 'simple-string) i)))

;;; str.encode and bytes.decode

(defun registry-codec (encoding)
  "The CodecInfo the registry has for ENCODING."
  (py-call (py-getattr (import-module "_codecs") "lookup") encoding))

(defun py-encode (text &optional (encoding "utf-8") errors)
  (let ((codec (builtin-codec (or encoding "utf-8"))))
    (if codec
        (encode-text text codec errors)
        (let ((result (py-call (py-getattr (registry-codec encoding) "encode") text (or errors "strict"))))
          (svref (native-value result) 0)))))

(defun py-decode (octets &optional (encoding "utf-8") errors)
  (let ((codec (builtin-codec (or encoding "utf-8"))))
    (if codec
        (values (decode-octets octets codec errors))
        (let ((result (py-call (py-getattr (registry-codec encoding) "decode") octets (or errors "strict"))))
          (svref (native-value result) 0)))))

;;; _codecs

(defvar *codec-search* nil "search functions, newest last")
(defvar *codec-cache* (make-hash-table :test 'equal))
(defvar *codec-errors* (make-hash-table :test 'equal))

(defun codec-lookup (encoding)
  (let ((name (codec-name encoding)))
    (or (gethash name *codec-cache*)
        (progn
          ;; The encodings package registers the search function for
          ;; the codecs of the standard library.
          (when (null *codec-search*)
            (python-handler-case (import-module "encodings")
              (py-raised (c)
                (unless (instancep (delivered (raised-exception c)) (builtin-type "ImportError"))
                  (resignal c)))))
          (dolist (search *codec-search*)
            (let ((info (py-call search name)))
              (when info
                (return-from codec-lookup (setf (gethash name *codec-cache*) info)))))
          (py-error "LookupError" "unknown encoding: ~A" (py-str encoding))))))

(defun octets-of (x)
  (let ((v (native-value x)))
    (cond ((typep v '(vector (unsigned-byte 8))) v)
          ((and (py-object-p v) (instance-slot v "obj")) (octets-of (instance-slot v "obj")))
          (t (type-fail "a bytes-like object is required, not '~A'" (type-name x))))))

(defun define-codecs-module ()
  (setf *codec-search* nil)
  (clrhash *codec-cache*)
  (clrhash *codec-errors*)
  ;; The attributes of the Unicode errors come from their arguments.
  (dolist (class '("UnicodeDecodeError" "UnicodeEncodeError"))
    (let ((dict (py-type-dict (builtin-type class))) (decode (equal class "UnicodeDecodeError")))
      (loop for name in '("encoding" "object" "start" "end" "reason") for i from 0
            do (let ((i i))
                 (setf (gethash name dict)
                       (py-property (lambda (self)
                                      (let ((args (py-exception-args self)))
                                        (if (> (length args) i) (svref args i) nil)))))))
      (setf (gethash "__str__" dict)
            (native-method
             "__str__"
             (lambda (self)
               (let ((args (py-exception-args self)))
                 (if (/= (length args) 5)
                     (exception-str self)
                     (destructuring-bind (encoding object start end reason) (coerce args 'list)
                       (if (= (- end start) 1)
                           (if decode
                               (format nil "'~A' codec can't decode byte 0x~(~2,'0X~) in position ~D: ~A"
                                       encoding (aref object start) start reason)
                               (format nil "'~A' codec can't encode character '~A' in position ~D: ~A"
                                       encoding
                                       (let ((code (char-code (char object start))))
                                         (cond ((< code 256) (format nil "\\x~(~2,'0X~)" code))
                                               ((< code 65536) (format nil "\\u~(~4,'0X~)" code))
                                               (t (format nil "\\U~(~8,'0X~)" code))))
                                       start reason))
                           (format nil "'~A' codec can't ~A ~A in position ~D-~D: ~A"
                                   encoding (if decode "decode" "encode") (if decode "bytes" "characters")
                                   start (1- end) reason))))))))))
  (setf (gethash "_codecs" *native-modules*)
        (lambda ()
          (let ((m (make-module "_codecs")))
            (define-module-functions m
              ("register" (search)
               (unless (callable-p search) (type-fail "argument must be callable"))
               (setf *codec-search* (append *codec-search* (list search)))
               nil)
              ("unregister" (search)
               (setf *codec-search* (remove search *codec-search*))
               (clrhash *codec-cache*)
               nil)
              ("lookup" (encoding) (codec-lookup encoding))
              ("_forget_codec" (encoding) (remhash (codec-name encoding) *codec-cache*) nil)
              ("register_error" (name handler) (setf (gethash name *codec-errors*) handler) nil)
              ("_unregister_error" (name) (bool (remhash name *codec-errors*)))
              ("lookup_error" (name)
               (or (gethash name *codec-errors*)
                   (if (member name '("strict" "ignore" "replace" "surrogateescape" "surrogatepass"
                                      "backslashreplace" "xmlcharrefreplace" "namereplace")
                               :test #'equal)
                       ;; The builtin handlers are applied inside the codecs.
                       (setf (gethash name *codec-errors*)
                             (let ((name name))
                               (lambda (exception)
                                 (if (string= name "strict")
                                     (raise exception)
                                     (type-fail "the '~A' error handler works only inside a builtin codec" name)))))
                       (py-error "LookupError" "unknown error handler name '~A'" name))))
              ("encode" :keywords (args keywords)
               (destructuring-bind (object &optional (encoding (keyword-value keywords "encoding" "utf-8"))
                                             (errors (keyword-value keywords "errors" "strict")))
                   args
                 (if (and (stringp object) (builtin-codec encoding))
                     (py-encode object encoding errors)
                     (svref (native-value (py-call (py-getattr (codec-lookup encoding) "encode") object errors))
                            0))))
              ("decode" :keywords (args keywords)
               (destructuring-bind (object &optional (encoding (keyword-value keywords "encoding" "utf-8"))
                                             (errors (keyword-value keywords "errors" "strict")))
                   args
                 (if (builtin-codec encoding)
                     (py-decode (octets-of object) encoding errors)
                     (svref (native-value (py-call (py-getattr (codec-lookup encoding) "decode") object errors))
                            0))))
              ("charmap_build" (map)
               (let ((d (make-dict)))
                 (loop for c across map for i from 0 do (dict-set d (char-code c) i))
                 d))
              ("charmap_decode" (data &optional errors table)
               (let* ((octets (octets-of data)) (handler (error-handler errors))
                      (out (make-array (length octets) :element-type 'character :fill-pointer 0 :adjustable t)))
                 (loop for b across octets for i from 0
                       do (let ((c (cond ((null table) (code-char b))
                                         ((stringp table) (and (< b (length table)) (char table b)))
                                         (t (let ((v (dict-get (native-value table) b)))
                                              (cond ((integerp v) (code-char v))
                                                    ((and (stringp v) (= (length v) 1)) (char v 0))
                                                    (t nil)))))))
                            (if (and c (/= (char-code c) #xFFFE))
                                (vector-push-extend c out)
                                (ecase handler
                                  (:strict (unicode-error "UnicodeDecodeError" :latin-1 octets i (1+ i)
                                                          "character maps to <undefined>"))
                                  (:ignore)
                                  ((:replace :backslash :xml) (vector-push-extend (code-char #xFFFD) out))
                                  ((:escape :pass) (vector-push-extend (code-char b) out))))))
                 (vector (coerce out 'simple-string) (length octets))))
              ("charmap_encode" (text &optional errors table)
               (let ((handler (error-handler errors))
                     (out (make-array (length text) :element-type '(unsigned-byte 8) :fill-pointer 0 :adjustable t)))
                 (loop for c across text for i from 0
                       do (let ((b (if (null table)
                                       (and (< (char-code c) 256) (char-code c))
                                       (dict-get (native-value table) (char-code c)))))
                            (if (integerp b)
                                (vector-push-extend b out)
                                (ecase handler
                                  (:strict (unicode-error "UnicodeEncodeError" :latin-1 text i (1+ i)
                                                          "character maps to <undefined>"))
                                  (:ignore)
                                  ((:replace :backslash :xml :escape :pass) (vector-push-extend 63 out))))))
                 (vector (coerce out '(simple-array (unsigned-byte 8) (*))) (length text)))))
            ;; name_encode(text, errors) and name_decode(bytes, errors, final).
            (loop for (name codec) in '(("utf_8" :utf-8) ("ascii" :ascii) ("latin_1" :latin-1)
                                        ("utf_16" :utf-16) ("utf_16_le" :utf-16-le) ("utf_16_be" :utf-16-be)
                                        ("utf_32" :utf-32) ("utf_32_le" :utf-32-le) ("utf_32_be" :utf-32-be))
                  do (let ((codec codec))
                       (module-set m (format nil "~A_encode" name)
                                   (lambda (text &optional errors &rest more)
                                     (declare (ignore more))
                                     (unless (stringp (native-value text))
                                       (type-fail "argument 1 must be str, not ~A" (type-name text)))
                                     (let ((text (native-value text)))
                                       (vector (encode-text text codec errors) (length text)))))
                       (module-set m (format nil "~A_decode" name)
                                   (lambda (data &optional errors (final :false))
                                     (multiple-value-bind (text used)
                                         (decode-octets (octets-of data) codec errors
                                                        (or (member codec '(:ascii :latin-1)) (truthy final)))
                                       (vector text used))))))
            m))))
