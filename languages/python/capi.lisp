;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; The egpy side of the C-API adapter (languages/python/capi/*.c, built
;;; as libegpycapi.so). Extension modules run against real C objects
;;; with CPython 3.14's layouts. This file moves values across:
;;;
;;;  - Immutable values, and lists and dicts, cross by value.
;;;  - Any other C object is a PY-FOREIGN instance of a mirror PY-TYPE
;;;    made from its C type. The instance owns one reference.
;;;  - Any other egpy object crosses as a handle, which C wraps in a
;;;    proxy whose slots call back here.
;;;
;;; Both sides read and write one pinned byte vector. A message is
;;; decoded completely before either side sends another, so decoding
;;; never calls C: what it cannot finish it leaves in *UNFINISHED*.

;;; Wire tags, as in capi/egpy.h.
(defconstant +t-null+ 0) (defconstant +t-none+ 1) (defconstant +t-true+ 2) (defconstant +t-false+ 3)
(defconstant +t-notimplemented+ 4) (defconstant +t-ellipsis+ 5) (defconstant +t-int64+ 6)
(defconstant +t-bigint+ 7) (defconstant +t-float+ 8) (defconstant +t-str+ 9) (defconstant +t-bytes+ 10)
(defconstant +t-tuple+ 11) (defconstant +t-list+ 12) (defconstant +t-dict+ 13) (defconstant +t-obj+ 14)
(defconstant +t-handle+ 15) (defconstant +t-type+ 16) (defconstant +t-complex+ 17)
(defconstant +t-bytearray+ 18) (defconstant +t-set+ 19) (defconstant +t-frozenset+ 20)
(defconstant +t-slice+ 21) (defconstant +t-typeobj+ 22) (defconstant +t-valued+ 23)

;;; Requests, in either direction.
(defconstant +op-release+ 1) (defconstant +op-call+ 2) (defconstant +op-getattr+ 3)
(defconstant +op-setattr+ 4) (defconstant +op-unary+ 5) (defconstant +op-binary+ 6)
(defconstant +op-compare+ 7) (defconstant +op-getitem+ 8) (defconstant +op-setitem+ 9)
(defconstant +op-contains+ 10) (defconstant +op-import+ 11) (defconstant +op-grow+ 12)
(defconstant +op-warn+ 13) (defconstant +op-isinstance+ 14)
(defconstant +op-load+ 32) (defconstant +op-decref+ 33) (defconstant +op-typeinfo+ 34)
(defconstant +op-module-dict+ 35) (defconstant +op-fetch+ 36) (defconstant +op-counts+ 37)

(defconstant +u-repr+ 1) (defconstant +u-str+ 2) (defconstant +u-hash+ 3) (defconstant +u-len+ 4)
(defconstant +u-iter+ 5) (defconstant +u-next+ 6) (defconstant +u-bool+ 7) (defconstant +u-neg+ 8)
(defconstant +u-pos+ 9) (defconstant +u-abs+ 10) (defconstant +u-invert+ 11) (defconstant +u-int+ 12)
(defconstant +u-float+ 13) (defconstant +u-index+ 14) (defconstant +u-dir+ 15) (defconstant +u-type+ 16)

;;; Bits of a C type's protocols, as in capi/bridge.c.
(defconstant +s-call+ 1) (defconstant +s-len+ 2) (defconstant +s-getitem+ 4) (defconstant +s-setitem+ 8)
(defconstant +s-contains+ 16) (defconstant +s-iter+ 32) (defconstant +s-next+ 64) (defconstant +s-hash+ 128)
(defconstant +s-compare+ 256) (defconstant +s-number+ 512) (defconstant +s-bool+ 1024)
(defconstant +s-int+ 2048) (defconstant +s-float+ 4096) (defconstant +s-index+ 8192)
(defconstant +s-new+ 16384) (defconstant +s-exception+ 32768)

;;; ---- State ----------------------------------------------------------

(defvar *capi* nil "True once the adapter library is loaded and initialized.")
(defvar *buffer* nil "The pinned message buffer.")
(defvar *buffer-address* 0)
(defvar *call-address* 0 "egpy_call")
(defvar *set-buffer-address* 0 "egpy_set_buffer")
(defvar *call-descriptor* nil)
(defvar *callback* nil)

(defvar *handles* (make-hash-table :test 'eql) "Handle to the egpy object C holds a proxy for.")
(defvar *handle-of* (make-hash-table :test 'eq) "That object to its handle.")
(defvar *free-handles* nil)
(defvar *released* nil
  "Handles whose proxies C has freed. They are dropped only before egpy
next sends a message, because the reply being decoded may still name them.")
(defvar *next-handle* 1)

(defvar *foreign* (make-hash-table :test 'eql)
  "C object address to a weak token for its PY-FOREIGN, for identity and release.")
(defvar *foreign-count* 0)
(defvar *foreign-sweep* 4096 "Collect dead foreign objects when this many are registered.")
(defvar *sweep-due* nil "True when the registry has outgrown *FOREIGN-SWEEP*.")
(defvar *decrefs* nil "Addresses whose reference egpy no longer needs.")
(defvar *mirrors* (make-hash-table :test 'eql) "C type address to its mirror type.")
(defvar *unfinished* nil "Mirror types made while decoding, to fill in afterwards.")
(defvar *builtin-table* nil "The types both sides know by index.")
(defvar *builtin-index* (make-hash-table :test 'eq))

;;; ---- The buffer -----------------------------------------------------

(defun buffer-address (vector) (egcl-prim:foreign-operation 27 vector 1))

(defun put-u64-into (octets at value)
  ;; The low 64 bits of VALUE, two's complement. Constant shifts of a
  ;; fixnum stay fixnums: masking with 2^64-1 first would make a bignum.
  (setf (aref octets at) (logand value 255)
        (aref octets (+ at 1)) (logand (ash value -8) 255)
        (aref octets (+ at 2)) (logand (ash value -16) 255)
        (aref octets (+ at 3)) (logand (ash value -24) 255)
        (aref octets (+ at 4)) (logand (ash value -32) 255)
        (aref octets (+ at 5)) (logand (ash value -40) 255)
        (aref octets (+ at 6)) (logand (ash value -48) 255)
        (aref octets (+ at 7)) (logand (ash value -56) 255))
  nil)

(defun raw-call (address &rest arguments)
  "Call the C function at ADDRESS with unsigned 64-bit ARGUMENTS."
  (let* ((n (length arguments))
         (d (make-array (+ 4 (* 9 n)) :element-type '(unsigned-byte 8) :initial-element 0)))
    (setf (aref d 0) 8 (aref d 1) #xff (aref d 2) #xff)
    (loop for a in arguments for at from 4 by 9
          do (setf (aref d at) 8) (put-u64-into d (1+ at) a))
    (or (egcl-prim:foreign-operation 9 address d)
        (progn (egcl-thread:thread-yield) (egcl-prim:foreign-operation 13)))))

(defun ensure-buffer (size)
  "Make the buffer hold SIZE bytes, keeping what is in it."
  (when (> size (length *buffer*))
    (let ((fresh (egcl-ffi:make-shareable-byte-vector (max size (* 2 (length *buffer*))))))
      (replace fresh *buffer*)
      (setf *buffer* fresh *buffer-address* (buffer-address fresh))
      (raw-call *set-buffer-address* *buffer-address* (length fresh)))))

;;; Writers take a position and return the next one.

(defun put-u8 (at v)
  (when (>= at (length *buffer*)) (ensure-buffer (+ at 64)))
  (setf (aref *buffer* at) v)
  (1+ at))

(defun put-u32 (at v)
  (when (> (+ at 4) (length *buffer*)) (ensure-buffer (+ at 64)))
  (let ((b *buffer*))
    (setf (aref b at) (logand v 255)
          (aref b (+ at 1)) (logand (ash v -8) 255)
          (aref b (+ at 2)) (logand (ash v -16) 255)
          (aref b (+ at 3)) (logand (ash v -24) 255)))
  (+ at 4))

(defun put-u64 (at v)
  (when (> (+ at 8) (length *buffer*)) (ensure-buffer (+ at 64)))
  (put-u64-into *buffer* at v)
  (+ at 8))

(defun put-octets (at octets)
  (let ((n (length octets)))
    (when (> (+ at n) (length *buffer*)) (ensure-buffer (+ at n 64)))
    (let ((b *buffer*))
      (dotimes (i n) (setf (aref b (+ at i)) (aref octets i))))
    (+ at n)))

(defun get-u32 (at)
  (let ((b *buffer*))
    (logior (aref b at) (ash (aref b (+ at 1)) 8) (ash (aref b (+ at 2)) 16) (ash (aref b (+ at 3)) 24))))

(defun get-u56 (at)
  (let ((b *buffer*))
    (logior (aref b at) (ash (aref b (+ at 1)) 8) (ash (aref b (+ at 2)) 16) (ash (aref b (+ at 3)) 24)
            (ash (aref b (+ at 4)) 32) (ash (aref b (+ at 5)) 40) (ash (aref b (+ at 6)) 48))))

(defun get-u64 (at)
  "An unsigned 64-bit value: an address or a handle."
  (logior (get-u56 at) (ash (aref *buffer* (+ at 7)) 56)))

(defun get-s64 (at)
  (let ((high (aref *buffer* (+ at 7))))
    (logior (get-u56 at) (ash (if (> high 127) (- high 256) high) 56))))

(defun get-octets (at n)
  (let ((out (make-array n :element-type '(unsigned-byte 8))) (b *buffer*))
    (dotimes (i n) (setf (aref out i) (aref b (+ at i))))
    out))

;;; ---- UTF-8 ----------------------------------------------------------

(defun utf8-length (string)
  (let ((n 0))
    (dotimes (i (length string) n)
      (let ((c (char-code (char string i))))
        (incf n (cond ((< c #x80) 1) ((< c #x800) 2) ((< c #x10000) 3) (t 4)))))))

(defun put-string (at string)
  "Write STRING at AT as a byte count and UTF-8. Return the next position."
  (let* ((n (utf8-length string)) (at (put-u32 at n)))
    (when (> (+ at n) (length *buffer*)) (ensure-buffer (+ at n 64)))
    (let ((b *buffer*))
      (dotimes (i (length string))
        (let ((c (char-code (char string i))))
          (cond ((< c #x80) (setf (aref b at) c) (incf at))
                ((< c #x800) (setf (aref b at) (logior #xc0 (ash c -6))
                                   (aref b (+ at 1)) (logior #x80 (logand c #x3f)))
                             (incf at 2))
                ((< c #x10000) (setf (aref b at) (logior #xe0 (ash c -12))
                                     (aref b (+ at 1)) (logior #x80 (logand (ash c -6) #x3f))
                                     (aref b (+ at 2)) (logior #x80 (logand c #x3f)))
                               (incf at 3))
                (t (setf (aref b at) (logior #xf0 (ash c -18))
                         (aref b (+ at 1)) (logior #x80 (logand (ash c -12) #x3f))
                         (aref b (+ at 2)) (logior #x80 (logand (ash c -6) #x3f))
                         (aref b (+ at 3)) (logior #x80 (logand c #x3f)))
                   (incf at 4))))))
    at))

(defun utf8-string (at n)
  "The text of N UTF-8 bytes at AT in the buffer."
  (let ((b *buffer*) (end (+ at n)) (count 0))
    ;; Each character starts with a byte that is not a continuation byte.
    (loop for i from at below end
          do (unless (= (logand (aref b i) #xc0) #x80) (incf count)))
    (let ((out (make-string count)) (i 0))
      (loop while (< at end) do
        (let* ((c (aref b at))
               (len (cond ((< c #x80) 1) ((< c #xe0) 2) ((< c #xf0) 3) (t 4))))
          (when (> (+ at len) end) (setf len 1))
          (when (< i count)
            (setf (char out i)
                  (code-char
                   (case len
                     (1 c)
                     (2 (logior (ash (logand c #x1f) 6) (logand (aref b (+ at 1)) #x3f)))
                     (3 (logior (ash (logand c #x0f) 12) (ash (logand (aref b (+ at 1)) #x3f) 6)
                                (logand (aref b (+ at 2)) #x3f)))
                     (t (logior (ash (logand c #x07) 18) (ash (logand (aref b (+ at 1)) #x3f) 12)
                                (ash (logand (aref b (+ at 2)) #x3f) 6) (logand (aref b (+ at 3)) #x3f)))))))
          (incf i)
          (incf at len)))
      out)))

;;; ---- Handles: egpy objects C refers to ------------------------------

(defun handle-for (object)
  (or (gethash object *handle-of*)
      (let ((id (or (pop *free-handles*) (prog1 *next-handle* (incf *next-handle*)))))
        (setf (gethash id *handles*) object (gethash object *handle-of*) id)
        id)))

(defun drop-released ()
  (loop while *released* do
    (let ((id (pop *released*)))
      (multiple-value-bind (object found) (gethash id *handles*)
        (when found
          (remhash id *handles*)
          (remhash object *handle-of*)
          (push id *free-handles*))))))

;;; ---- Foreign objects ------------------------------------------------

;; A C object in egpy: an instance of the mirror of its C type. It owns
;; one reference to the object at POINTER.
(defstruct (py-foreign (:include py-object) (:constructor %make-py-foreign (type pointer))) pointer)

(defun sweep-foreign ()
  "Forget the foreign objects the collector has dropped and queue their references."
  (let ((dead nil))
    (maphash (lambda (pointer token)
               (unless (egcl-prim:weak-reference token) (push pointer dead)))
             *foreign*)
    (dolist (pointer dead)
      (remhash pointer *foreign*)
      (push pointer *decrefs*))
    (setf *foreign-count* (hash-table-count *foreign*))))

(defun reclaim-foreign ()
  ;; C objects are freed only when the collector drops their wrappers,
  ;; and it does not know how much C memory a wrapper holds. So collect
  ;; when the registry has grown: the nursery first, everything if that
  ;; freed less than half.
  (setf *sweep-due* nil)
  (let ((before *foreign-count*))
    (egcl-prim:request-gc nil)
    (sweep-foreign)
    (when (> (* 2 *foreign-count*) before)
      (egcl-prim:request-gc t)
      (sweep-foreign)))
  (setf *foreign-sweep* (max 4096 (* 2 *foreign-count*))))

(defun foreign-object (pointer type-pointer)
  "The egpy object for the C object at POINTER, whose reference egpy now owns."
  (let* ((token (gethash pointer *foreign*))
         (existing (and token (egcl-prim:weak-reference token))))
    (cond (existing (push pointer *decrefs*) existing)
          (t
           ;; A dead wrapper's reference is still held: this one replaces it.
           (when token (push pointer *decrefs*))
           (let ((object (%make-py-foreign (mirror-type type-pointer) pointer)))
             (setf (gethash pointer *foreign*) (egcl-prim:weak-reference (cons nil nil) object))
             (when (> (incf *foreign-count*) *foreign-sweep*) (setf *sweep-due* t))
             object)))))

;;; ---- Encoding -------------------------------------------------------

(defun put-object (at value)
  "Write VALUE at AT in the buffer. Return the next position."
  (cond
    ((eq value +unbound+) (put-u8 at +t-null+))
    ((null value) (put-u8 at +t-none+))
    ((stringp value) (put-string (put-u8 at +t-str+) value))
    ((integerp value)
     ;; A compound type specifier here costs over a microsecond a test.
     (if (or (typep value 'fixnum) (<= -9223372036854775808 value 9223372036854775807))
         (put-u64 (put-u8 at +t-int64+) value)
         (let ((hex (map '(vector (unsigned-byte 8)) #'char-code
                         (format nil "~:[~;-~]~(~X~)" (minusp value) (abs value)))))
           (put-octets (put-u32 (put-u8 at +t-bigint+) (length hex)) hex))))
    ((floatp value)
     (put-u64 (put-u8 at +t-float+)
              (logior (ash (egcl-prim:double-high value) 32) (egcl-prim:double-low value))))
    ((complexp value)
     (flet ((bits (x) (logior (ash (egcl-prim:double-high x) 32) (egcl-prim:double-low x))))
       (put-u64 (put-u64 (put-u8 at +t-complex+) (bits (realpart value))) (bits (imagpart value)))))
    ((symbolp value)
     (put-u8 at (case value
                  (:true +t-true+) (:false +t-false+) (:not-implemented +t-notimplemented+)
                  (:ellipsis +t-ellipsis+)
                  (t (return-from put-object (put-handle at value))))))
    ((simple-vector-p value)
     (let ((at (put-u32 (put-u8 at +t-tuple+) (length value))))
       (dotimes (i (length value) at) (setf at (put-object at (svref value i))))))
    ((typep value '(vector (unsigned-byte 8)))
     (put-octets (put-u32 (put-u8 at +t-bytes+) (length value)) value))
    ((py-list-p value)
     (let* ((items (py-list-items value))
            (at (put-u32 (put-u8 at +t-list+) (length items))))
       (dotimes (i (length items) at) (setf at (put-object at (aref items i))))))
    ((py-dict-p value)
     (let ((at (put-u32 (put-u8 at +t-dict+) (py-dict-count value))))
       (dict-each value (lambda (k v) (setf at (put-object (put-object at k) v))))
       at))
    ((py-foreign-p value) (put-u64 (put-u64 (put-u8 at +t-obj+) (py-foreign-pointer value)) 0))
    ((py-set-p value)
     (let ((at (put-u32 (put-u8 at (if (py-set-frozen value) +t-frozenset+ +t-set+)) (set-count value))))
       (dolist (item (set-items value) at) (setf at (put-object at item)))))
    ((py-type-p value)
     (let ((index (gethash value *builtin-index*)))
       (cond (index (put-u32 (put-u8 at +t-type+) index))
             ((py-type-foreign value) (put-u64 (put-u64 (put-u8 at +t-obj+) (py-type-foreign value)) 0))
             (t (put-handle at value)))))
    ((py-module-p value)
     (if (py-module-foreign value)
         (put-u64 (put-u64 (put-u8 at +t-obj+) (py-module-foreign value)) 0)
         (put-handle at value)))
    ((py-slice-p value)
     (put-object (put-object (put-object (put-u8 at +t-slice+) (py-slice-start value))
                             (py-slice-stop value))
                 (py-slice-step value)))
    (t (put-handle at value))))

(defun put-handle (at value)
  (put-u64 (put-u8 at +t-handle+) (handle-for value)))

;;; ---- Decoding -------------------------------------------------------

(defun get-object (at)
  "Read one object at AT in the buffer. Return it and the next position."
  (let ((tag (aref *buffer* at)) (at (1+ at)))
    (case tag
      (#.+t-null+ (values +unbound+ at))
      (#.+t-none+ (values nil at))
      (#.+t-true+ (values :true at))
      (#.+t-false+ (values :false at))
      (#.+t-notimplemented+ (values :not-implemented at))
      (#.+t-ellipsis+ (values :ellipsis at))
      (#.+t-int64+ (values (get-s64 at) (+ at 8)))
      (#.+t-bigint+ (let* ((n (get-u32 at)) (text (map 'string #'code-char (get-octets (+ at 4) n)))
                           (negative (char= (char text 0) #\-)))
                      (values (let ((m (parse-integer text :start (if negative 1 0) :radix 16)))
                                (if negative (- m) m))
                              (+ at 4 n))))
      (#.+t-float+ (let ((bits (get-u64 at)))
                     (values (egcl-prim:words-double (ldb (byte 32 0) bits) (ash bits -32)) (+ at 8))))
      (#.+t-complex+
       (flet ((double (at)
                (let ((bits (get-u64 at)))
                  (egcl-prim:words-double (ldb (byte 32 0) bits) (ash bits -32)))))
         (values (complex (double at) (double (+ at 8))) (+ at 16))))
      (#.+t-str+ (let ((n (get-u32 at))) (values (utf8-string (+ at 4) n) (+ at 4 n))))
      ((#.+t-bytes+ #.+t-bytearray+)
       (let ((n (get-u32 at))) (values (get-octets (+ at 4) n) (+ at 4 n))))
      ((#.+t-tuple+ #.+t-list+)
       (let* ((n (get-u32 at)) (v (make-array n)) (at (+ at 4)) (item nil))
         (dotimes (i n)
           (multiple-value-setq (item at) (get-object at))
           (setf (svref v i) (if (eq item +unbound+) nil item)))
         (values (if (eql tag +t-tuple+) v (make-list-from v)) at)))
      ((#.+t-set+ #.+t-frozenset+)
       (let* ((n (get-u32 at)) (items nil) (at (+ at 4)) (item nil))
         (dotimes (i n)
           (multiple-value-setq (item at) (get-object at))
           (push item items))
         (values (make-set (nreverse items) (eql tag +t-frozenset+)) at)))
      (#.+t-dict+ (let* ((n (get-u32 at)) (d (make-dict)) (at (+ at 4)) (k nil) (v nil))
                    (dotimes (i n)
                      (multiple-value-setq (k at) (get-object at))
                      (multiple-value-setq (v at) (get-object at))
                      (dict-set d k v))
                    (values d at)))
      (#.+t-slice+ (let (start stop step)
                     (multiple-value-setq (start at) (get-object at))
                     (multiple-value-setq (stop at) (get-object at))
                     (multiple-value-setq (step at) (get-object at))
                     (values (py-slice start stop step) at)))
      (#.+t-obj+ (values (foreign-object (get-u64 at) (get-u64 (+ at 8))) (+ at 16)))
      ;; An object of a C type derived from float, str and the like
      ;; carries its value, as an instance of a Python subclass does.
      (#.+t-valued+
       (let ((object (foreign-object (get-u64 at) (get-u64 (+ at 8)))))
         (multiple-value-bind (value next) (get-object (+ at 16))
           (setf (py-object-value object) value)
           (values object next))))
      (#.+t-typeobj+ (let ((pointer (get-u64 at)))
                       ;; A mirror keeps the reference it was first sent with.
                       (when (gethash pointer *mirrors*) (push pointer *decrefs*))
                       (values (mirror-type pointer) (+ at 8))))
      (#.+t-handle+ (values (gethash (get-u64 at) *handles*) (+ at 8)))
      (#.+t-type+ (values (svref *builtin-table* (get-u32 at)) (+ at 4)))
      (t (error "egpy C API: bad tag ~D in a message from C" tag)))))

;;; ---- Requests to C --------------------------------------------------

(defun flush-decrefs ()
  (when *sweep-due* (reclaim-foreign))
  (loop while *decrefs* do
    (let ((batch (coerce (shiftf *decrefs* nil) 'simple-vector)))
      (c-request +op-decref+ 0 batch +unbound+ +unbound+))))

(defun finish-unfinished ()
  "Fill in the mirror types that decoding created."
  (loop while *unfinished* do (fill-mirror (pop *unfinished*))))

(defvar *trace-requests* nil)

(defun trace-text (x)
  "X for a trace line. It must not ask C or run Python: only values that
print by themselves are shown."
  (cond ((eq x +unbound+) "-")
        ((or (stringp x) (numberp x) (null x) (symbolp x)) (py-repr x))
        ((simple-vector-p x) (format nil "(~{~A~^, ~})" (map 'list #'trace-text x)))
        ((py-type-p x) (format nil "<class ~A>" (py-type-name x)))
        ((py-module-p x) (format nil "<module ~A>" (py-module-name x)))
        (t (format nil "<~A>" (type-name x)))))

(defun c-request (op code a b c)
  "Ask C. Return its answer, or raise the Python exception it raised."
  (drop-released)
  ;; EGPY_TRACE_CAPI=1 lists each request sent to C.
  (when *trace-requests*
    (format *error-output* "to C: ~D/~D~{ ~A~}~%" op code
            (mapcar #'trace-text (list a b c))))
  (let ((at (put-object (put-object (put-object (put-u32 (put-u8 0 op) code) a) b) c)))
    (declare (ignorable at))
    (let ((status (raw-call *call-address*)))
      (when (eql status 2)
        ;; The answer needs a larger buffer.
        (ensure-buffer (+ (get-u64 0) 64))
        (put-u8 0 +op-fetch+)
        (setf status (raw-call *call-address*)))
      (if (eql status 0)
          (let ((answer (get-object 0)))
            (finish-unfinished)
            answer)
          (multiple-value-bind (type at) (get-object 0)
            (let ((args (get-object at)))
              (finish-unfinished)
              (raise-from-c type args)))))))

(defun raise-from-c (type args)
  (let* ((class (if (and (py-type-p type) (subtype-p type (builtin-type "BaseException")))
                    type
                    (builtin-type "RuntimeError")))
         (e (%make-py-exception class)))
    (setf (py-exception-args e) (if (simple-vector-p args) args (vector args)))
    (raise e)))

(defun foreign-call (callable args keywords)
  "Call a C callable with a list of ARGS and an alist of KEYWORDS."
  (flush-decrefs)
  (c-request +op-call+ 0 callable (coerce args 'simple-vector)
             (if keywords
                 (let ((d (make-dict))) (loop for (k . v) in keywords do (dict-set d k v)) d)
                 +unbound+)))

;;; ---- Mirror types ---------------------------------------------------

(defun mirror-type (pointer)
  "The egpy type for the C type at POINTER. A new one is filled in later."
  (or (gethash pointer *mirrors*)
      (let ((type (%make-py-type :name "?" :native :builtin)))
        (setf (py-type-foreign type) pointer
              (py-type-mro type) (list type)
              (gethash pointer *mirrors*) type)
        (push type *unfinished*)
        type)))

(defmacro foreign-method (name (args keywords) &body body)
  `(native-method ,name (builtin-lambda ,name (,args ,keywords) ,@body)))

(defun fill-mirror (type)
  (destructuring-bind (full-name bases slots special-names)
      (coerce (c-request +op-typeinfo+ 0 type +unbound+ +unbound+) 'list)
    (let* ((dot (position #\. full-name :from-end t))
           (bases (or (remove-if-not #'py-type-p (coerce bases 'list)) (list (builtin-type "object"))))
           (dict (py-type-dict type)))
      (setf (py-type-name type) (if dot (subseq full-name (1+ dot)) full-name)
            (py-type-module type) (if dot (subseq full-name 0 dot) "builtins")
            (py-type-bases type) bases
            (py-type-mro type) (compute-mro type bases))
      (if (logtest slots +s-exception+)
          ;; An exception class made in C is an ordinary egpy exception
          ;; class: egpy makes and raises its instances.
          (setf (py-type-native type) nil)
          (flet ((method (name fn) (setf (gethash name dict) (native-method name fn)))
                 (unary (code) (lambda (self) (c-request +op-unary+ code self +unbound+ +unbound+))))
            (setf (gethash "__new__" dict)
                  (py-staticmethod (builtin-lambda "__new__" (args keywords)
                                     (foreign-call (first args) (rest args) keywords))))
            (method "__getattr__" (lambda (self name) (c-request +op-getattr+ 0 self name +unbound+)))
            (method "__setattr__" (lambda (self name v) (c-request +op-setattr+ 0 self name v) nil))
            (method "__delattr__" (lambda (self name) (c-request +op-setattr+ 0 self name +unbound+) nil))
            (method "__repr__" (unary +u-repr+))
            (method "__str__" (unary +u-str+))
            (when (logtest slots +s-call+)
              (setf (gethash "__call__" dict)
                    (foreign-method "__call__" (args keywords)
                      (foreign-call (first args) (rest args) keywords))))
            (when (logtest slots +s-len+) (method "__len__" (unary +u-len+)))
            (when (logtest slots +s-getitem+)
              (method "__getitem__" (lambda (self k) (c-request +op-getitem+ 0 self k +unbound+))))
            (when (logtest slots +s-setitem+)
              (method "__setitem__" (lambda (self k v) (c-request +op-setitem+ 0 self k v) nil))
              (method "__delitem__" (lambda (self k) (c-request +op-setitem+ 0 self k +unbound+) nil)))
            (when (logtest slots +s-contains+)
              (method "__contains__" (lambda (self x) (c-request +op-contains+ 0 self x +unbound+))))
            (when (logtest slots +s-iter+) (method "__iter__" (unary +u-iter+)))
            (when (logtest slots +s-next+)
              (method "__next__" (lambda (self)
                                   (let ((v (c-request +op-unary+ +u-next+ self +unbound+ +unbound+)))
                                     (if (eq v +unbound+) (raise (make-exception "StopIteration")) v)))))
            (if (logtest slots +s-hash+)
                (method "__hash__" (unary +u-hash+))
                (setf (gethash "__hash__" dict) nil))
            (when (logtest slots +s-compare+)
              (loop for (name . op) in '(("__lt__" . 0) ("__le__" . 1) ("__eq__" . 2)
                                         ("__ne__" . 3) ("__gt__" . 4) ("__ge__" . 5))
                    do (let ((op op))
                         (method name (lambda (self other) (c-request +op-compare+ op self other +unbound+))))))
            (when (logtest slots +s-number+)
              (loop for (nil name reflected) in +operator-methods+
                    for code in '(0 1 2 12 11 3 5 13 6 7 8 10 9)
                    do (let ((code code))
                         (method name (lambda (self other) (c-request +op-binary+ code self other +unbound+)))
                         (method reflected (lambda (self other) (c-request +op-binary+ code other self +unbound+)))))
              (method "__neg__" (unary +u-neg+))
              (method "__pos__" (unary +u-pos+))
              (method "__abs__" (unary +u-abs+))
              (method "__invert__" (unary +u-invert+)))
            (when (logtest slots +s-bool+) (method "__bool__" (unary +u-bool+)))
            (when (logtest slots +s-int+) (method "__int__" (unary +u-int+)))
            (when (logtest slots +s-float+) (method "__float__" (unary +u-float+)))
            (when (logtest slots +s-index+) (method "__index__" (unary +u-index+)))
            ;; Special methods with no slot, such as __format__, are
            ;; looked up on the class: forward each one the type defines.
            (dolist (name (iterate-list special-names))
              (unless (nth-value 1 (gethash name dict))
                (let ((name name))
                  (setf (gethash name dict)
                        (foreign-method name (args keywords)
                          (call-general (c-request +op-getattr+ 0 (first args) name +unbound+)
                                        (rest args) keywords))))))))
      (incf *method-epoch*)
      type)))

;;; ---- Requests from C ------------------------------------------------

(defparameter +binary-symbols+ #("+" "-" "*" "%" :divmod "**" "<<" ">>" "&" "^" "|" "//" "/" "@"))

(defun perform (op code a b c)
  "What C asked for. Returns a value, or +UNBOUND+ for no value."
  (case op
    (#.+op-call+ (call-general a (coerce b 'list)
                               (if (py-dict-p c)
                                   (let ((keywords nil))
                                     (dict-each c (lambda (k v) (push (cons k v) keywords)))
                                     (nreverse keywords))
                                   nil)))
    (#.+op-getattr+ (py-getattr a b))
    (#.+op-setattr+ (if (eq c +unbound+) (py-delattr a b) (py-setattr a b c)) nil)
    (#.+op-getitem+ (get-item a b))
    (#.+op-setitem+ (if (eq c +unbound+) (delete-item a b) (set-item a b c)) nil)
    (#.+op-contains+ (contains a b))
    (#.+op-compare+ (ecase code
                      (0 (compare "<" a b)) (1 (compare "<=" a b)) (2 (equal-op a b))
                      (3 (not-equal-op a b)) (4 (compare ">" a b)) (5 (compare ">=" a b))))
    (#.+op-isinstance+ (bool (if (zerop code)
                                 (instancep a b)
                                 (and (py-type-p a) (py-type-p b) (subtype-p a b)))))
    (#.+op-import+ (import-module a))
    (#.+op-warn+ nil)
    (#.+op-binary+
     (let* ((inplace (>= code 32)) (symbol (svref +binary-symbols+ (if inplace (- code 32) code))))
       (cond ((eq symbol :divmod) (vector (binary-operation "//" a b) (binary-operation "%" a b)))
             ((and (equal symbol "**") (not (eq c +unbound+))) (power a b c))
             (inplace (inplace-operation symbol a b))
             (t (binary-operation symbol a b)))))
    (#.+op-unary+
     (ecase code
       (#.+u-repr+ (py-repr a))
       (#.+u-str+ (py-str a))
       (#.+u-hash+ (py-hash a))
       (#.+u-len+ (py-len a))
       (#.+u-iter+ (py-iter a))
       (#.+u-next+ (let ((v (py-next a))) (if (eq v +stop+) +unbound+ v)))
       (#.+u-bool+ (truth a))
       (#.+u-neg+ (negate a))
       (#.+u-pos+ (positive a))
       (#.+u-abs+ (py-abs a))
       (#.+u-invert+ (invert a))
       (#.+u-int+ (call-general (builtin-type "int") (list a) nil))
       (#.+u-float+ (to-float a))
       (#.+u-index+ (check-index a))
       (#.+u-dir+ (make-list-from (directory-of a)))
       (#.+u-type+ (py-type-of a))))
    (t (py-error "SystemError" "unknown request ~D from the C API" op))))

(defun exception-class-for-c (class)
  "The nearest class of CLASS's that C has a type for."
  (or (find-if (lambda (c) (or (gethash c *builtin-index*) (py-type-foreign c))) (py-type-mro class))
      (builtin-type "Exception")))

(defun upcall ()
  ;; C wrote a request in the buffer and waits for the answer there. No
  ;; nonlocal exit may leave this function: C frames are below it.
  (let ((op (aref *buffer* 0)))
    (cond
      ((eql op +op-grow+) (ensure-buffer (+ (get-u64 1) 64)))
      ((eql op +op-release+)
       (let ((n (get-u32 1)))
         (dotimes (i n) (push (get-u64 (+ 5 (* 8 i))) *released*))))
      (t
       (let ((code (get-u32 1)) (a nil) (b nil) (c nil) (at 5))
         (multiple-value-setq (a at) (get-object at))
         (multiple-value-setq (b at) (get-object at))
         (setf c (get-object at))
         (drop-released)
         (let ((status 0) (result nil) (type nil))
           (python-handler-case
               (with-python-errors
                 (finish-unfinished)
                 (when *trace-requests*
                   (format *error-output* "from C: ~D/~D~{ ~A~}~%" op code
                           (mapcar #'trace-text (list a b c))))
                 (setf result (let ((*request* (list op code a b c))) (perform op code a b c))))
             (error (condition)
               (let* ((condition (translate-condition condition))
                      (e (delivered (raised-exception condition))))
                 (setf status 1
                       type (exception-class-for-c (py-type-of e))
                       result (if (py-exception-p e) (py-exception-args e) (vector))))))
           (let ((at (put-u8 0 status)))
             (if (eql status 0)
                 (put-object at result)
                 (put-object (put-object at type) result)))))))))

;;; ---- Loading --------------------------------------------------------

(defun adapter-library ()
  (or (egcl-ext:getenv "EGPY_CAPI")
      (let ((exe (ignore-errors (namestring (truename "/proc/self/exe")))))
        (and exe (concatenate 'string (subseq exe 0 (1+ (position #\/ exe :from-end t)))
                              "libegpycapi.so")))))

(defun ensure-capi ()
  (setf *trace-requests* (and (egcl-ext:getenv "EGPY_TRACE_CAPI") t))
  (unless *capi*
    (let ((path (adapter-library)))
      (unless (and path (probe-file path))
        (py-error "ImportError" "the egpy C API adapter (libegpycapi.so) was not found; build it with make egpy-capi or set EGPY_CAPI"))
      (let ((library (egcl-ffi:load-foreign-library path)))
        (flet ((address (name)
                 (egcl-ffi:pointer-address (egcl-ffi:foreign-symbol-pointer name library))))
          (setf *buffer* (egcl-ffi:make-shareable-byte-vector 65536)
                *buffer-address* (buffer-address *buffer*)
                *call-address* (address "egpy_call")
                *set-buffer-address* (address "egpy_set_buffer")
                *callback* (egcl-ffi:make-callback #'upcall :void '()))
          (clrhash *handles*) (clrhash *handle-of*) (clrhash *foreign*) (clrhash *mirrors*)
          (clrhash *builtin-index*)
          (setf *free-handles* nil *next-handle* 1 *decrefs* nil *unfinished* nil *foreign-count* 0
                *released* nil)
          (let* ((count (raw-call (address "egpy_init") *buffer-address* (length *buffer*)
                                  (egcl-ffi:pointer-address (egcl-ffi:callback-pointer *callback*))))
                 (table (make-array count)))
            ;; Pair each C builtin type with egpy's type of the same name.
            (dotimes (i count)
              (let* ((n (raw-call (address "egpy_type_name") i))
                     (name (utf8-string 0 n))
                     (type (or (gethash name *builtin-types*)
                               (define-builtin-type name '("object")))))
                (setf (svref table i) type)
                (unless (gethash type *builtin-index*) (setf (gethash type *builtin-index*) i))))
            (setf *builtin-table* table))
          (setf *capi* t))))))

(defun load-extension-module (dotted file)
  "Import the extension module in FILE as DOTTED."
  (ensure-capi)
  (flush-decrefs)
  (let* ((short (subseq dotted (1+ (or (position #\. dotted :from-end t) -1))))
         (object (c-request +op-load+ 0 (namestring (truename file))
                            (concatenate 'string "PyInit_" short) dotted))
         (module (make-module dotted)))
    (unless (py-foreign-p object)
      (py-error "ImportError" "~A did not make a module" file))
    (setf (py-module-foreign module) (py-foreign-pointer object)
          (gethash dotted *modules*) module)
    ;; The module object stays alive with the module.
    (remhash (py-foreign-pointer object) *foreign*)
    (dict-each (c-request +op-module-dict+ 0 object +unbound+ +unbound+)
               (lambda (name value) (when (stringp name) (module-set module name value))))
    module))

(defun capi-live-objects ()
  "How many C objects the adapter has allocated and not freed."
  (if *capi*
      (progn (flush-decrefs) (c-request +op-counts+ 0 +unbound+ +unbound+ +unbound+))
      0))

(defun capi-collect ()
  "Release the C objects whose egpy wrappers the collector has dropped."
  (when *capi*
    (sweep-foreign)
    (flush-decrefs))
  nil)

(defun foreign-type-attribute (type name)
  "An attribute of a C type, or the unbound marker."
  (python-handler-case (c-request +op-getattr+ 0 type name +unbound+)
    (py-raised (c)
      (if (instancep (delivered (raised-exception c)) (builtin-type "AttributeError"))
          +unbound+
          (resignal c)))))
