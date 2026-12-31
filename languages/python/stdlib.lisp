;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; What CPython's own library needs from the interpreter beyond the
;;; core language in builtins.lisp:
;;;
;;; - builtin types and functions: complex, bytearray, memoryview, the
;;;   rest of bytes, exec and eval, unions, template strings;
;;; - the object protocol the library introspects: annotations, the
;;;   descriptors of type, the attributes of functions;
;;; - modules CPython compiles into its interpreter, which have no
;;;   shared object for the C-API adapter to load: _weakref here, and
;;;   posix.lisp, sre.lisp and codecs.lisp. Those written in Python are
;;;   in lib/ and are saved in the image by EMBED-LIBRARY.

(defmacro define-module-functions (module &body functions)
  "Bind each (NAME LAMBDA-LIST . BODY) in MODULE as a builtin function."
  `(progn
     ,@(loop for (name lambda-list . body) in functions
             collect (if (eq lambda-list :keywords)
                         `(module-set ,module ,name (builtin-lambda ,name ,(first body) ,@(rest body)))
                         `(module-set ,module ,name (lambda ,lambda-list ,@body))))))

(defun new-instance (class)
  "A bare instance of CLASS, which may be a subclass of a native type."
  (if (subtype-p class (builtin-type "BaseException")) (%make-py-exception class) (%make-py-object class)))

(defun instance-slot (object name &optional default)
  (let ((d (py-object-dict object)))
    (if d (multiple-value-bind (v found) (gethash name d) (if found v default)) default)))

(defun (setf instance-slot) (value object name)
  (setf (gethash name (instance-dict object t)) value))

;;; ---- _weakref ---------------------------------------------------------

;; A reference does not keep its referent alive. Callbacks are not run
;; when a referent dies: the collector has no hook for it.

(defun weakly-referenceable-p (x)
  (or (py-object-p x) (py-type-p x) (py-function-p x) (py-list-p x) (py-dict-p x) (py-set-p x)
      (py-module-p x) (bound-method-p x) (py-iterator-p x) (functionp x)))

(defun weak-referent (reference)
  (let ((token (instance-slot reference ".token")))
    (and token (egcl-prim:weak-reference token))))

(defun define-weakref-module ()
  (let ((ref (define-builtin-type "weakref" '("object") :native nil)))
    (setf (py-type-module ref) "weakref")
    (let ((dict (py-type-dict ref)))
      (setf (gethash "__new__" dict)
            (py-staticmethod
             (lambda (class object &optional callback)
               (unless (weakly-referenceable-p object)
                 (type-fail "cannot create weak reference to '~A' object" (type-name object)))
               (let ((r (new-instance class)))
                 (setf (instance-slot r ".token") (egcl-prim:weak-reference (cons nil nil) object)
                       (instance-slot r "__callback__") callback)
                 r)))
            (gethash "__init__" dict)
            (native-method "__init__" (builtin-lambda "__init__" (args keywords) nil))
            (gethash "__call__" dict) (native-method "__call__" #'weak-referent)
            (gethash "__hash__" dict)
            (native-method "__hash__"
                           (lambda (self)
                             (or (instance-slot self ".hash")
                                 (let ((o (weak-referent self)))
                                   (unless o (type-fail "weak object has gone away"))
                                   (setf (instance-slot self ".hash") (py-hash o))))))
            (gethash "__eq__" dict)
            (native-method "__eq__"
                           (lambda (self other)
                             (cond ((not (and (py-object-p other) (instance-slot other ".token"))) :not-implemented)
                                   (t (let ((a (weak-referent self)) (b (weak-referent other)))
                                        (bool (if (and a b) (py-eq a b) (eq self other))))))))
            (gethash "__repr__" dict)
            (native-method "__repr__"
                           (lambda (self)
                             (let ((o (weak-referent self)))
                               (if o
                                   (format nil "<weakref at ~A; to '~A' at ~A>" (address self) (type-name o) (address o))
                                   (format nil "<weakref at ~A; dead>" (address self))))))))
    (setf (gethash "_weakref" *native-modules*)
          (lambda ()
            (let ((m (make-module "_weakref")))
              (module-set m "ref" ref)
              (module-set m "ReferenceType" ref)
              (module-set m "ProxyType" (builtin-type "weakproxy"))
              (module-set m "CallableProxyType" (builtin-type "weakcallableproxy"))
              (define-module-functions m
                ;; A proxy here is the object itself, which it keeps alive.
                ("proxy" (object &optional callback) (declare (ignore callback)) object)
                ("getweakrefcount" (object) (declare (ignore object)) 0)
                ("getweakrefs" (object) (declare (ignore object)) (py-list))
                ("_remove_dead_weakref" (dict key)
                 (let ((value (dict-get dict key)))
                   (when (and (py-object-p value) (instance-slot value ".token") (null (weak-referent value)))
                     (dict-delete dict key))
                   nil)))
              m)))))

(defun define-stdlib-modules ()
  (dolist (name '("weakproxy" "weakcallableproxy"))
    (unless (gethash name *builtin-types*) (define-builtin-type name '("object"))))
  (define-weakref-module)
  (define-posix-modules)
  (define-sre-module)
  (define-codecs-module))

;;; ---- Helpers for objects with named fields -----------------------------

(defun bag (type-name &rest plist)
  "An object of builtin TYPE-NAME with the attributes of PLIST."
  (let ((o (%make-py-object (builtin-type type-name))))
    (loop for (name value) on plist by #'cddr do (setf (instance-slot o name) value))
    o))

(defun struct-sequence-type (name fields)
  "A tuple subclass whose items are also the attributes FIELDS, like
CPython's sys.version_info and os.stat_result."
  (let ((class (create-class name (list (builtin-type "tuple")) (make-hash-table :test 'equal))))
    (loop for field in fields for i from 0
          do (let ((i i))
               (setf (gethash field (py-type-dict class))
                     (py-property (lambda (self) (svref (native-value self) i))))))
    (setf (gethash "__repr__" (py-type-dict class))
          (native-method "__repr__"
                         (lambda (self)
                           (format nil "~A(~{~A~^, ~})" name
                                   (loop for field in fields for v across (native-value self)
                                         collect (format nil "~A=~A" field (py-repr v)))))))
    class))

(defun struct-sequence (class &rest values)
  (let ((o (%make-py-object class)))
    (setf (py-object-value o) (coerce values 'simple-vector))
    o))

;;; ---- complex ------------------------------------------------------------

(defun parse-complex-text (text)
  (let* ((s (string-trim " ()" (remove #\Space text)))
         (j (and (plusp (length s)) (char-equal (char s (1- (length s))) #\j)))
         ;; The sign that starts the imaginary part, not an exponent's.
         (split (and j (position-if (lambda (c) (find c "+-")) s :from-end t
                                    :end (1- (length s))))))
    (when (and split (plusp split) (char-equal (char s (1- split)) #\e))
      (setf split (position-if (lambda (c) (find c "+-")) s :from-end t :end (1- split))))
    (flet ((number (part)
             (cond ((member part '("" "+") :test #'string=) 1d0)
                   ((string= part "-") -1d0)
                   (t (to-float part)))))
      (cond ((not j) (complex (to-float s) 0d0))
            ((or (null split) (zerop split)) (complex 0d0 (number (subseq s 0 (1- (length s))))))
            (t (complex (to-float (subseq s 0 split))
                        (number (subseq s split (1- (length s))))))))))

(defun define-complex-type ()
  (let ((dict (py-type-dict (builtin-type "complex"))))
    (setf (gethash "real" dict) (py-property (lambda (self) (realpart (native-value self))))
          (gethash "imag" dict) (py-property (lambda (self) (imagpart (native-value self))))
          (gethash "conjugate" dict) (native-method "conjugate" #'conjugate)
          (gethash "__abs__" dict) (native-method "__abs__" #'abs)))
  ;; Real numbers have the same attributes.
  (dolist (name '("int" "float"))
    (let ((dict (py-type-dict (builtin-type name))))
      (unless (nth-value 1 (gethash "real" dict))
        (setf (gethash "real" dict) (py-property (lambda (self) (numeric (native-value self))))
              (gethash "imag" dict) (py-property (lambda (self) (if (floatp (native-value self)) 0d0 0)))
              (gethash "conjugate" dict)
              (let ((m (native-method "conjugate" #'numeric)))
                (setf (native-method-value-type m) t)
                m))))))

;;; ---- bytearray and memoryview ------------------------------------------

;; A bytearray is an object that carries an adjustable vector of octets,
;; so it shares the methods of bytes. Those return bytes.

(defun octets-from (source &optional encoding)
  (let ((source (native-value source)))
    (cond ((eq source +unbound+) (make-array 0 :element-type '(unsigned-byte 8)))
          ((stringp source)
           (unless encoding (type-fail "string argument without an encoding"))
           (py-encode source encoding))
          ((integerp source) (make-array source :element-type '(unsigned-byte 8) :initial-element 0))
          ((typep source '(vector (unsigned-byte 8))) (copy-seq source))
          (t (coerce (mapcar #'check-index (iterate-list source)) '(vector (unsigned-byte 8)))))))

(defun adjustable-octets (octets)
  (let ((v (make-array (max 8 (length octets)) :element-type '(unsigned-byte 8)
                                                 :adjustable t :fill-pointer (length octets))))
    (replace v octets)
    v))

(defun make-bytearray (octets &optional (class (builtin-type "bytearray")))
  (let ((o (%make-py-object class)))
    (setf (py-object-value o) (adjustable-octets octets))
    o))

(defun define-bytearray-type ()
  (let ((dict (py-type-dict (builtin-type "bytearray"))))
    ;; Its instances are objects that carry a value.
    (setf (py-type-native (builtin-type "bytearray")) nil)
    ;; The methods of bytes, on the octets the bytearray carries.
    ;; Where bytes gives bytes back, a bytearray gives a bytearray.
    (maphash (lambda (name method)
               (when (and (native-method-p method) (not (nth-value 1 (gethash name dict))))
                 (let ((fn (native-method-fn method)))
                   (setf (gethash name dict)
                         (let ((m (native-method
                                   name
                                   (if (equal name "__radd__")
                                       fn
                                       (lambda (&rest args)
                                         (let ((result (apply fn args)))
                                           (if (typep result '(vector (unsigned-byte 8)))
                                               (make-bytearray result)
                                               result)))))))
                           (setf (native-method-value-type m) t)
                           m)))))
             (py-type-dict (builtin-type "bytes")))
    (setf (gethash "__new__" dict)
          (py-staticmethod (lambda (class &optional (source +unbound+) encoding errors)
                             (declare (ignore errors))
                             (make-bytearray (octets-from source encoding) class))))
    (flet ((method (name fn)
             (let ((m (native-method name fn)))
               (setf (native-method-value-type m) t (gethash name dict) m))))
      (method "__init__" (lambda (self &rest ignored) (declare (ignore self ignored)) nil))
      (method "__repr__" (lambda (self) (format nil "bytearray(~A)" (py-repr (coerce self '(simple-array (unsigned-byte 8) (*)))))))
      (method "__setitem__" (lambda (self index value)
                              (if (py-slice-p index)
                                  (multiple-value-bind (start stop step) (slice-indices index (length self))
                                    (unless (= step 1) (type-fail "extended slice assignment to a bytearray is not supported"))
                                    (let* ((new (octets-from value)) (stop (max start stop))
                                           (tail (subseq self stop)))
                                      (setf (fill-pointer self) start)
                                      (loop for b across new do (vector-push-extend b self))
                                      (loop for b across tail do (vector-push-extend b self))))
                                  (setf (aref self (normalize-index (check-index index) (length self) "bytearray"))
                                        (check-index value)))
                              nil))
      (method "__delitem__" (lambda (self index)
                              (multiple-value-bind (start stop)
                                  (if (py-slice-p index)
                                      (multiple-value-bind (start stop step) (slice-indices index (length self))
                                        (unless (= step 1)
                                          (type-fail "deleting an extended slice of a bytearray is not supported"))
                                        (values start (max start stop)))
                                      (let ((i (normalize-index (check-index index) (length self) "bytearray")))
                                        (values i (1+ i))))
                                (replace self self :start1 start :start2 stop)
                                (decf (fill-pointer self) (- stop start)))
                              nil))
      (method "append" (lambda (self value) (vector-push-extend (check-index value) self) nil))
      (method "extend" (lambda (self values)
                         (loop for b across (octets-from values) do (vector-push-extend b self))
                         nil))
      (method "clear" (lambda (self) (setf (fill-pointer self) 0) nil))
      ;; resize(n): drop the bytes past n, or add zero bytes up to it.
      (method "resize" (lambda (self size)
                         (let ((size (check-index size)))
                           (when (minusp size) (py-error "ValueError" "Can only resize to positive sizes, got ~D" size))
                           (if (<= size (length self))
                               (setf (fill-pointer self) size)
                               (loop while (< (length self) size) do (vector-push-extend 0 self))))
                         nil))
      (method "insert" (lambda (self index value)
                         (let* ((n (length self))
                                (i (let ((i (check-index index))) (max 0 (min n (if (minusp i) (+ i n) i))))))
                           (vector-push-extend 0 self)
                           (replace self self :start1 (1+ i) :start2 i :end2 n)
                           (setf (aref self i) (check-index value)))
                         nil))
      (method "remove" (lambda (self value)
                         (let ((i (position (check-index value) self)))
                           (unless i (py-error "ValueError" "value not found in bytearray"))
                           (replace self self :start1 i :start2 (1+ i))
                           (decf (fill-pointer self)))
                         nil))
      (method "reverse" (lambda (self) (replace self (reverse self)) nil))
      (method "pop" (lambda (self &optional (index -1))
                      (let* ((i (normalize-index (check-index index) (length self) "bytearray"))
                             (value (aref self i)))
                        (replace self self :start1 i :start2 (1+ i))
                        (decf (fill-pointer self))
                        value)))
      (method "copy" (lambda (self) (make-bytearray self))))
    (setf (gethash "__iadd__" dict)
          (native-method "__iadd__" (lambda (self values)
                                      (let ((octets (native-value self)))
                                        (loop for b across (octets-from values) do (vector-push-extend b octets)))
                                      self))))
  (define-memoryview-type))

;;; memoryview: a window on the bytes of a bytes or bytearray object.
;;; A slice of a view is a view of the same bytes, and writing through
;;; a view of a bytearray changes the bytearray.

(defun view-p (x)
  (and (py-object-p x) (subtype-p (py-object-type x) (builtin-type "memoryview"))))

(defun view-bounds (view)
  "The vector a view looks at, and the start and end of its window."
  (let* ((vector (native-value (instance-slot view "obj")))
         (start (instance-slot view ".start" 0))
         (end (min (length vector) (instance-slot view ".end" (length vector)))))
    (values vector (min start end) end)))

(defun view-octets (view)
  "A copy of the bytes VIEW shows."
  (multiple-value-bind (vector start end) (view-bounds view)
    (let ((out (make-array (- end start) :element-type '(unsigned-byte 8))))
      (replace out vector :start2 start :end2 end)
      out)))

(defun make-view (class object start end &optional (format "B") (size 1))
  (let ((view (new-instance class)))
    (setf (instance-slot view "obj") object
          (instance-slot view ".start") start
          (instance-slot view ".end") end
          (instance-slot view ".format") format
          (instance-slot view ".size") size)
    view))

(defun view-store (view position octets)
  "Write OCTETS into what VIEW shows, from POSITION in the view."
  (unless (py-object-p (instance-slot view "obj")) (type-fail "cannot modify read-only memory"))
  (multiple-value-bind (vector start end) (view-bounds view)
    (when (> (+ start position (length octets)) end)
      (py-error "ValueError" "memoryview assignment: lvalue and rvalue have different structures"))
    (replace vector octets :start1 (+ start position))
    nil))

(defun define-memoryview-type ()
  (let ((dict (py-type-dict (builtin-type "memoryview"))))
    (setf (py-type-native (builtin-type "memoryview")) nil)
    (setf (gethash "__new__" dict)
          (py-staticmethod
           (lambda (class object)
             (cond ((view-p object)
                    (multiple-value-bind (vector start end) (view-bounds object)
                      (declare (ignore vector))
                      (make-view class (instance-slot object "obj") start end
                                 (instance-slot object ".format" "B") (instance-slot object ".size" 1))))
                   ((typep (native-value object) '(vector (unsigned-byte 8)))
                    (make-view class object 0 (length (native-value object))))
                   (t (type-fail "memoryview: a bytes-like object is required, not '~A'" (type-name object)))))))
    (flet ((method (name fn) (setf (gethash name dict) (native-method name fn)))
           (size (self) (instance-slot self ".size" 1))
           (item (octets at size)
             (loop for j from 0 below size sum (ash (aref octets (+ at j)) (* 8 j)))))
      (method "tobytes" (lambda (self &rest ignored) (declare (ignore ignored)) (view-octets self)))
      (method "__bytes__" #'view-octets)
      (method "hex" (lambda (self) (format nil "~(~{~2,'0X~}~)" (coerce (view-octets self) 'list))))
      ;; cast(format) shows the bytes as unsigned integers of 1, 2, 4 or 8 bytes.
      (method "cast" (lambda (self format &rest shape)
                       (declare (ignore shape))
                       (multiple-value-bind (vector start end) (view-bounds self)
                         (declare (ignore vector))
                         (make-view (py-type-of self) (instance-slot self "obj") start end format
                                    (cond ((member format '("B" "b" "c") :test #'equal) 1)
                                          ((member format '("H" "h") :test #'equal) 2)
                                          ((member format '("I" "i") :test #'equal) 4)
                                          ((member format '("L" "l" "Q" "q" "N" "n" "P") :test #'equal) 8)
                                          (t (py-error "ValueError" "memoryview: destination format must be a native single character format")))))))
      (method "tolist" (lambda (self)
                         (let ((size (size self)) (data (view-octets self)))
                           (make-list-from
                            (loop for i from 0 below (length data) by size collect (item data i size))))))
      (method "__len__" (lambda (self)
                          (multiple-value-bind (vector start end) (view-bounds self)
                            (declare (ignore vector))
                            (floor (- end start) (size self)))))
      (method "__getitem__"
              (lambda (self key)
                (multiple-value-bind (vector start end) (view-bounds self)
                  (let ((size (size self)) (count (- end start)))
                    (if (py-slice-p key)
                        (multiple-value-bind (from to step) (slice-indices key (floor count size))
                          (unless (= step 1) (py-error "NotImplementedError" "memoryview slices with a step are not supported"))
                          (make-view (py-type-of self) (instance-slot self "obj")
                                     (+ start (* size from)) (+ start (* size (max from to)))
                                     (instance-slot self ".format" "B") size))
                        (item vector (+ start (* size (normalize-index (check-index key) (floor count size) "memoryview")))
                              size))))))
      (method "__setitem__"
              (lambda (self key value)
                (multiple-value-bind (vector start end) (view-bounds self)
                  (declare (ignore vector))
                  (if (py-slice-p key)
                      (multiple-value-bind (from to step) (slice-indices key (- end start))
                        (unless (= step 1) (py-error "NotImplementedError" "memoryview slices with a step are not supported"))
                        (let ((octets (octets-of value)))
                          (unless (= (length octets) (- (max from to) from))
                            (py-error "ValueError" "memoryview assignment: lvalue and rvalue have different structures"))
                          (view-store self from octets)))
                      (view-store self (normalize-index (check-index key) (- end start) "memoryview")
                                  (vector (check-index value)))))))
      (method "__iter__" (lambda (self) (py-iter (view-octets self))))
      (method "__eq__" (lambda (self other)
                         (let ((theirs (native-value other)))
                           (cond ((view-p other) (bool (equalp (view-octets self) (view-octets other))))
                                 ((typep theirs '(vector (unsigned-byte 8)))
                                  (bool (equalp (view-octets self) (coerce theirs '(simple-array (unsigned-byte 8) (*))))))
                                 (t :not-implemented)))))
      (method "release" (lambda (self) (declare (ignore self)) nil))
      (method "toreadonly" (lambda (self)
                             (let ((copy (view-octets self)))
                               (make-view (py-type-of self) copy 0 (length copy)))))
      (method "__enter__" (lambda (self) self))
      (method "__exit__" (lambda (self &rest ignored) (declare (ignore self ignored)) nil))
      (flet ((length-of (self)
               (multiple-value-bind (vector start end) (view-bounds self)
                 (declare (ignore vector))
                 (- end start))))
        (setf (gethash "nbytes" dict) (py-property #'length-of)
              (gethash "readonly" dict) (py-property (lambda (self) (bool (not (py-object-p (instance-slot self "obj"))))))
              (gethash "format" dict) (py-property (lambda (self) (instance-slot self ".format" "B")))
              (gethash "itemsize" dict) (py-property (lambda (self) (size self)))
              (gethash "ndim" dict) (py-property (lambda (self) (declare (ignore self)) 1))
              (gethash "shape" dict) (py-property (lambda (self) (vector (floor (length-of self) (size self)))))
              (gethash "strides" dict) (py-property (lambda (self) (vector (size self))))
              (gethash "contiguous" dict) (py-property (lambda (self) (declare (ignore self)) :true))
              (gethash "c_contiguous" dict) (py-property (lambda (self) (declare (ignore self)) :true)))))))

;;; ---- The rest of the methods of bytes ----------------------------------

;; Methods that bytes shares with str run the str method on text with one
;; character per byte. Bytes above 127 become private-use characters,
;; which have no case and are not letters, digits or spaces: the bytes
;; methods are ASCII only.

(defun octets-text (octets)
  (map 'string (lambda (b) (code-char (if (< b 128) b (+ #xE000 b)))) octets))

(defun text-octets (text)
  (map '(simple-array (unsigned-byte 8) (*))
       (lambda (c) (let ((code (char-code c))) (if (< code 128) code (- code #xE000))))
       text))

(defun through-text (name)
  (let ((method (gethash name (py-type-dict (builtin-type "str")))))
    (labels ((in (x)
               (let ((v (native-value x)))
                 (cond ((typep v '(vector (unsigned-byte 8))) (octets-text v))
                       ((simple-vector-p v) (map 'simple-vector #'in v))
                       (t x))))
             (out (x)
               (cond ((stringp x) (text-octets x))
                     ((simple-vector-p x) (map 'simple-vector #'out x))
                     ((py-list-p x) (make-list-from (map 'list #'out (py-list-items x))))
                     (t x))))
      (lambda (self &rest args)
        (out (apply (native-method-fn method) (octets-text self) (mapcar #'in args)))))))

(defun define-bytes-extras ()
  (let ((dict (py-type-dict (builtin-type "bytes"))))
    (dolist (name '("capitalize" "center" "expandtabs" "isalnum" "isascii" "islower" "istitle" "isupper"
                    "ljust" "partition" "removeprefix" "removesuffix" "rindex" "rjust" "rpartition"
                    "rsplit" "splitlines" "swapcase" "title" "zfill"))
      (unless (nth-value 1 (gethash name dict))
        (when (native-method-p (gethash name (py-type-dict (builtin-type "str"))))
          (setf (gethash name dict) (value-method "bytes" name (through-text name))))))
    (flet ((method (name fn) (setf (gethash name dict) (value-method "bytes" name fn))))
      (method "translate"
              (lambda (self table &optional (delete +unbound+))
                (let ((table (and table (octets-arg table)))
                      (delete (if (eq delete +unbound+) #() (octets-arg delete)))
                      (out (make-array (length self) :element-type '(unsigned-byte 8) :fill-pointer 0)))
                  (when (and table (/= (length table) 256))
                    (py-error "ValueError" "translation table must be 256 characters long"))
                  (loop for b across self
                        do (unless (find b delete) (vector-push (if table (aref table b) b) out)))
                  (coerce out '(simple-array (unsigned-byte 8) (*)))))))
    (setf (gethash "maketrans" dict)
          (py-staticmethod
           (lambda (from to)
             (let ((from (octets-arg from)) (to (octets-arg to))
                   (table (make-array 256 :element-type '(unsigned-byte 8))))
               (unless (= (length from) (length to))
                 (py-error "ValueError" "maketrans arguments must have same length"))
               (dotimes (i 256) (setf (aref table i) i))
               (loop for a across from for b across to do (setf (aref table a) b))
               table)))
          (gethash "fromhex" dict)
          (py-classmethod
           (lambda (class text)
             (declare (ignore class))
             (let ((digits (remove-if (lambda (c) (find c '(#\Space #\Tab #\Newline))) text)))
               (when (or (oddp (length digits)) (notevery (lambda (c) (digit-char-p c 16)) digits))
                 (py-error "ValueError" "non-hexadecimal number found in fromhex() arg"))
               (let ((out (make-array (floor (length digits) 2) :element-type '(unsigned-byte 8))))
                 (dotimes (i (length out) out)
                   (setf (aref out i) (parse-integer digits :start (* 2 i) :end (+ 2 (* 2 i)) :radix 16))))))))))

;;; ---- exec, eval, compile and __import__ --------------------------------

(defun code-object (source filename mode)
  (bag "code" ".source" source "co_filename" filename ".mode" mode "co_name" "<module>"))

(defun py-compile (source filename mode &rest ignored)
  (declare (ignore ignored))
  (let ((source (native-value source)))
    (cond ((typep source '(vector (unsigned-byte 8))) (setf source (decode-bytes source)))
          ((not (stringp source)) (type-fail "compile() arg 1 must be a string, bytes or AST object")))
    (unless (member mode '("exec" "eval" "single") :test #'equal)
      (py-error "ValueError" "compile() mode must be 'exec', 'eval' or 'single'"))
    (code-object source (py-str filename) mode)))

(defun run-source (source namespace locals mode)
  "Run SOURCE with the Python mapping NAMESPACE as its globals. Names it
binds go to LOCALS when that is another mapping. For 'eval' mode return
the value of the expression."
  (let* ((filename "<string>")
         (text (cond ((stringp source) source)
                     ((typep source '(vector (unsigned-byte 8))) (decode-bytes source))
                     ((and (py-object-p source) (instance-slot source ".source"))
                      (setf filename (instance-slot source "co_filename")
                            mode (if (equal (instance-slot source ".mode") "eval") :eval mode))
                      (instance-slot source ".source"))
                     (t (type-fail "exec() arg 1 must be a string, bytes or code object"))))
         (live (and (py-namespace-p namespace) (py-namespace-cells namespace) (py-namespace-table namespace)))
         (table (or live (make-hash-table :test 'equal)))
         (before (make-hash-table :test 'equal)))
    (unless live
      ;; Globals in a table of cells, as compiled code needs them.
      (flet ((seed (mapping)
               (iterate (call-attribute mapping "keys")
                        (lambda (k)
                          (when (stringp k)
                            (let ((v (get-item mapping k)))
                              (setf (gethash k table) (cons v k) (gethash k before) v)))))))
        (seed namespace)
        (when (and locals (not (eq locals namespace))) (seed locals))))
    (let* ((*globals* table)
           (*module-name* (let ((cell (gethash "__name__" table))) (if cell (py-str (car cell)) "__main__")))
           (*source-name* filename)
           (text (if (eq mode :eval)
                     (format nil "__egpy_value__ = (~A~%)~%" (string-trim '(#\Space #\Tab #\Newline) text))
                     (if (and (plusp (length text)) (char= (char text (1- (length text))) #\Newline))
                         text
                         (format nil "~A~%" text)))))
      (run-compiled (compile-module text)))
    (let ((value (let ((cell (gethash "__egpy_value__" table)))
                   (when cell (prog1 (car cell) (remhash "__egpy_value__" table))))))
      (unless live
        ;; What the code bound or rebound goes back to the mappings.
        (let ((target (if (and locals (not (eq locals namespace))) locals namespace)))
          (maphash (lambda (k cell)
                     (unless (eq (car cell) +unbound+)
                       (multiple-value-bind (old found) (gethash k before)
                         (unless (and found (eq old (car cell)))
                           (set-item target k (car cell))))))
                   table)))
      value)))

(defun py-exec (source &optional globals locals &rest ignored)
  (declare (ignore ignored))
  (run-source source globals locals :exec)
  nil)

(defun py-eval (source &optional globals locals)
  (run-source source globals locals :eval))

(defun py-import (name &optional globals locals fromlist (level 0))
  (declare (ignore globals locals level))
  ;; import a.b gives a unless names are imported from it.
  (let ((module (import-module name)))
    (if (or (truthy fromlist) (not (find #\. name)))
        module
        (import-module (subseq name 0 (position #\. name))))))

;;; ---- sys ----------------------------------------------------------------

(defun extend-sys (m)
  (let ((version-info (struct-sequence-type "version_info" '("major" "minor" "micro" "releaselevel" "serial")))
        (flags (bag "SimpleNamespace"
                    "debug" 0 "inspect" 0 "interactive" 0 "optimize" 0 "dont_write_bytecode" 1
                    "no_user_site" 0 "no_site" 0 "ignore_environment" 0 "verbose" 0 "bytes_warning" 0
                    "quiet" 0 "hash_randomization" 0 "isolated" 0 "dev_mode" :false "utf8_mode" 1
                    "warn_default_encoding" 0 "safe_path" :false "int_max_str_digits" 4300
                    "gil" 1 "thread_inherit_context" 0 "context_aware_warnings" 0))
        (executable (or (ignore-errors (namestring (truename "/proc/self/exe"))) "egpy")))
    (module-set m "version_info" (struct-sequence version-info 3 14 0 "final" 0))
    (module-set m "hexversion" #x030E00F0)
    (module-set m "flags" flags)
    (module-set m "float_info"
                (bag "SimpleNamespace" "max" most-positive-double-float "min" 2.2250738585072014d-308
                     "epsilon" double-float-epsilon "dig" 15 "mant_dig" 53 "radix" 2 "max_exp" 1024
                     "min_exp" -1021 "max_10_exp" 308 "min_10_exp" -307 "rounds" 1))
    (module-set m "int_info" (bag "SimpleNamespace" "bits_per_digit" 30 "sizeof_digit" 4
                                  "default_max_str_digits" 4300 "str_digits_check_threshold" 640))
    (module-set m "implementation"
                (bag "SimpleNamespace" "name" "egpy" "cache_tag" nil "hexversion" #x030E00F0
                     "version" (struct-sequence version-info 3 14 0 "final" 0) "_multiarch" "x86_64-linux-gnu"
                     "supports_isolated_interpreters" :false))
    (module-set m "thread_info" (bag "SimpleNamespace" "name" "pthread" "lock" "mutex+cond" "version" nil))
    (module-set m "modules" (namespace-proxy *modules* nil))
    (module-set m "maxunicode" #x10FFFF)
    (module-set m "maxsize" (1- (expt 2 63)))
    (module-set m "executable" executable)
    (module-set m "_base_executable" executable)
    (module-set m "prefix" "/usr")
    (module-set m "exec_prefix" "/usr")
    (module-set m "base_prefix" "/usr")
    (module-set m "base_exec_prefix" "/usr")
    (module-set m "platlibdir" "lib")
    (module-set m "abiflags" "")
    (module-set m "float_repr_style" "short")
    (module-set m "dont_write_bytecode" :true)
    (module-set m "pycache_prefix" nil)
    (module-set m "warnoptions" (py-list))
    (module-set m "_xoptions" (make-dict))
    (module-set m "orig_argv" (make-list-from *argv*))
    (module-set m "meta_path" (py-list))
    (module-set m "path_hooks" (py-list))
    (module-set m "path_importer_cache" (make-dict))
    (module-set m "builtin_module_names"
                (coerce (sort (append (loop for k being the hash-keys of *native-modules* collect k)
                                      (loop for k being the hash-keys of *embedded-sources* collect k))
                              #'string<)
                        'simple-vector))
    (module-set m "stdlib_module_names" (make-set nil t))
    (module-set m "__stdout__" (lookup-attribute m "stdout"))
    (module-set m "__stderr__" (lookup-attribute m "stderr"))
    (module-set m "__stdin__" (lookup-attribute m "stdin"))
    (define-module-functions m
      ("getfilesystemencoding" () "utf-8")
      ("getfilesystemencodeerrors" () "surrogateescape")
      ("getdefaultencoding" () "utf-8")
      ("audit" (&rest ignored) (declare (ignore ignored)) nil)
      ("addaudithook" (hook) (declare (ignore hook)) nil)
      ("is_finalizing" () :false)
      ("getrefcount" (object) (declare (ignore object)) 2)
      ("getsizeof" (object &optional default) (declare (ignore object default)) 64)
      ("getswitchinterval" () 0.005d0)
      ("setswitchinterval" (interval) (declare (ignore interval)) nil)
      ("get_int_max_str_digits" () 4300)
      ("set_int_max_str_digits" (n) (declare (ignore n)) nil)
      ("getallocatedblocks" () 0)
      ("_is_gil_enabled" () :true)
      ("_is_interned" (s) (declare (ignore s)) :false)
      ("_getframemodulename" :keywords (args keywords) nil)
      ;; There are no frame objects. This one says nothing about the caller.
      ("_getframe" (&optional depth)
       (declare (ignore depth))
       (bag "frame" "f_globals" (let ((d (make-dict))) (dict-set d "__name__" "__main__") d)
                    "f_locals" (make-dict) "f_back" nil "f_lineno" 0 "f_builtins" (make-dict)
                    "f_code" (bag "code" "co_filename" "" "co_name" "" "co_flags" 0 "co_firstlineno" 0)))
      ("excepthook" (type value traceback) (declare (ignore type traceback))
       (when (py-exception-p value) (print-exception-chain value))
       nil)
      ("unraisablehook" (info) (declare (ignore info)) nil)
      ("displayhook" (value) (when value (write-line (py-repr value))) nil)
      ("gettrace" () nil)
      ("settrace" (f) (declare (ignore f)) nil)
      ("getprofile" () nil)
      ("setprofile" (f) (declare (ignore f)) nil))))

;;; ---- Python sources kept in the image ----------------------------------

;; Modules written in Python that stand in for extension modules
;; compiled into CPython: languages/python/lib/*.py, read at build time.

(defun embed-library (directory)
  (dolist (file (directory (merge-pathnames "*.py" directory)))
    (setf (gethash (pathname-name file) *embedded-sources*) (read-file-text (namestring file)))))

(defun load-embedded-module (name source)
  (let* ((globals (make-hash-table :test 'equal))
         (module (make-module name globals))
         (file (format nil "<egpy>/~A.py" name)))
    (setf (gethash name *modules*) module)
    (python-handler-case
        (let ((*globals* globals) (*module-name* name) (*source-name* file))
          (run-compiled (compile-module source)))
      (error (c) (remhash name *modules*) (resignal c)))
    module))

(defun typing-helper (name &rest arguments)
  (apply #'py-call (py-getattr (import-module "_typing") name) arguments))

(defun define-type-parameter-helpers ()
  (bind-builtin ".type-parameter" (lambda (name kind bound default) (typing-helper "_type_parameter" name kind bound default)))
  (bind-builtin ".type-alias" (lambda (name parameters value) (typing-helper "_type_alias" name parameters value)))
  (bind-builtin ".generic-base"
                (lambda (&rest parameters)
                  (get-item (py-getattr (import-module "_typing") "Generic")
                            (if (cdr parameters) (coerce parameters 'simple-vector) (first parameters))))))

;;; Template strings: t"..." (PEP 750)

(defun define-template-types ()
  (let ((template (define-builtin-type "Template" '("object") :native nil))
        (interpolation (define-builtin-type "Interpolation" '("object") :native nil)))
    (setf (py-type-module template) "string.templatelib"
          (py-type-module interpolation) "string.templatelib")
    (flet ((method (type name fn) (setf (gethash name (py-type-dict type)) (native-method name fn))))
      (setf (gethash "__match_args__" (py-type-dict interpolation))
            (vector "value" "expression" "conversion" "format_spec"))
      (method interpolation "__repr__"
              (lambda (self)
                (format nil "Interpolation(~A, ~A, ~A, ~A)"
                        (py-repr (instance-slot self "value")) (py-repr (instance-slot self "expression"))
                        (py-repr (instance-slot self "conversion")) (py-repr (instance-slot self "format_spec")))))
      (setf (gethash "values" (py-type-dict template))
            (py-property (lambda (self)
                           (map 'simple-vector (lambda (i) (instance-slot i "value"))
                                (instance-slot self "interpolations")))))
      ;; The strings that are not empty and the interpolations, in order.
      (method template "__iter__"
              (lambda (self)
                (let ((strings (instance-slot self "strings"))
                      (fields (instance-slot self "interpolations")) (items nil))
                  (loop for i from 0 below (length strings)
                        do (when (plusp (length (svref strings i))) (push (svref strings i) items))
                           (when (< i (length fields)) (push (svref fields i) items)))
                  (py-iter (make-list-from (nreverse items))))))
      (method template "__repr__"
              (lambda (self)
                (format nil "Template(strings=~A, interpolations=~A)"
                        (py-repr (instance-slot self "strings")) (py-repr (instance-slot self "interpolations")))))
      (bind-builtin ".template"
                    (lambda (strings fields)
                      (bag "Template" "strings" strings
                           "interpolations"
                           (map 'simple-vector
                                (lambda (field)
                                  (bag "Interpolation" "value" (svref field 0) "expression" (svref field 1)
                                       "conversion" (svref field 2) "format_spec" (svref field 3)))
                                fields)))))))

;;; Annotations

(defun evaluate-annotation (thunk)
  "The value of an annotation. One that names something not defined yet
is given as the name, a forward reference."
  (python-handler-case (py-call thunk)
    (py-raised (c)
      (let ((e (raised-exception c)))
        (if (instancep e (builtin-type "NameError"))
            (let* ((text (py-str (delivered e)))
                   (start (position #\' text))
                   (end (and start (position #\' text :start (1+ start)))))
              (if end (subseq text (1+ start) end) text))
            (resignal c))))))

(defun function-annotations (f)
  "f.__annotations__: computed when first read, then kept."
  (let ((dict (instance-dict f t)))
    (multiple-value-bind (cached found) (gethash "__annotations__" dict)
      (if found
          cached
          (setf (gethash "__annotations__" dict)
                (let ((pairs (gethash ".annotate" dict))
                      (annotate (gethash "__annotate__" dict)))
                  (cond (pairs (let ((d (make-dict)))
                                 (dolist (pair pairs d)
                                   (dict-set d (svref pair 0) (evaluate-annotation (svref pair 1))))))
                        (annotate (py-call annotate 1))
                        (t (make-dict)))))))))

(defun function-annotate (f)
  "f.__annotate__: a function of the format wanted, or None."
  (let ((dict (instance-dict f t)))
    (multiple-value-bind (annotate found) (gethash "__annotate__" dict)
      (cond (found annotate)
            ((gethash ".annotate" dict)
             (lambda (format)
               (if (member format '(1 2))
                   (function-annotations f)
                   (py-error "NotImplementedError" "egpy computes annotations as values only"))))
            (t nil)))))

(defun class-annotations (class)
  "cls.__annotations__: the class's own, never a base's."
  (let ((dict (py-type-dict class)))
    (multiple-value-bind (own found) (gethash "__annotations__" dict)
      (cond (found own)
            ((nth-value 1 (gethash "__annotations_cache__" dict)) (gethash "__annotations_cache__" dict))
            ((eq (py-type-native class) :builtin)
             (py-error "AttributeError" "type object '~A' has no attribute '__annotations__'" (py-type-name class)))
            (t (let ((annotate (gethash "__annotate__" dict)))
                 (setf (gethash "__annotations_cache__" dict)
                       (if annotate (py-call annotate 1) (make-dict)))))))))

(defun define-annotation-helpers ()
  (bind-builtin ".annotated"
                (lambda (&rest pairs)
                  (lambda (f)
                    (when (py-function-p f) (setf (gethash ".annotate" (instance-dict f t)) pairs))
                    f)))
  (bind-builtin ".annotation" #'evaluate-annotation)
  ;; The descriptors of type itself, as getset_descriptor objects.
  ;; inspect takes them from type.__dict__ to read a class without
  ;; running its metaclass.
  (let* ((type (builtin-type "type")) (dict (py-type-dict type))
         (descriptor (builtin-type "getset_descriptor")) (methods (py-type-dict descriptor)))
    (setf (gethash "__get__" methods)
          (native-method "__get__" (lambda (self instance &optional owner)
                                     (declare (ignore owner))
                                     (if instance (funcall (instance-slot self ".get") instance) self)))
          (gethash "__set__" methods)
          (native-method "__set__" (lambda (self instance value)
                                     (declare (ignore value))
                                     (py-error "AttributeError" "attribute '~A' of '~A' objects is not writable"
                                               (instance-slot self "__name__") (type-name instance))))
          (gethash "__repr__" methods)
          (native-method "__repr__" (lambda (self)
                                      (format nil "<attribute '~A' of '~A' objects>"
                                              (instance-slot self "__name__")
                                              (py-type-name (instance-slot self "__objclass__"))))))
    (flet ((getset (name get)
             (setf (gethash name dict)
                   (bag "getset_descriptor" "__name__" name "__objclass__" type ".get" get))))
      ;; These names are answered before the class's dictionaries are searched.
      (dolist (name '("__mro__" "__dict__" "__bases__" "__name__" "__qualname__" "__module__"))
        (let ((name name))
          (getset name (lambda (class) (lookup-attribute class name)))))
      ;; These are found here when no class in the order defines them. The
      ;; getter must not look the name up again: that search ends here.
      (dolist (name '("__base__" "__flags__" "__basicsize__" "__itemsize__" "__dictoffset__"
                      "__weakrefoffset__" "__text_signature__" "__type_params__"))
        (let ((name name))
          (getset name (lambda (class) (type-intrinsic class name)))))
      (getset "__doc__" (lambda (class) (values (gethash "__doc__" (py-type-dict class)))))
      (getset "__annotations__" #'class-annotations)
      (getset "__annotate__" (lambda (class) (values (gethash "__annotate__" (py-type-dict class))))))))

(defun define-more-builtins ()
  (define-match-helpers)
  (define-annotation-helpers)
  (define-template-types)
  (define-type-parameter-helpers)
  (define-object-protocol)
  (define-simple-namespace)
  (define-union-type)
  (define-generic-aliases)
  (define-mapping-proxy)
  (define-complex-type)
  (define-bytes-extras)
  (define-bytearray-type)
  (dolist (name '("complex" "bytearray" "memoryview"))
    (bind-builtin name (builtin-type name)))
  (bind-builtin "compile" #'py-compile)
  (bind-builtin "exec" #'py-exec)
  (bind-builtin "eval" #'py-eval)
  (bind-builtin "__import__"
                (builtin-lambda "__import__" (args keywords)
                  (destructuring-bind (name &optional (globals (keyword-value keywords "globals"))
                                              (locals (keyword-value keywords "locals"))
                                              (fromlist (keyword-value keywords "fromlist"))
                                              (level (keyword-value keywords "level" 0)))
                      args
                    (py-import name globals locals fromlist level))))
  (bind-builtin "__debug__" :true)
  (bind-builtin "aiter" (lambda (x) (type-fail "'~A' object is not an async iterable" (type-name x))))
  (bind-builtin "anext" (lambda (x &optional default)
                          (declare (ignore default))
                          (type-fail "'~A' object is not an async iterator" (type-name x)))))

(defun finish-native-modules ()
  "Run after the native modules are defined."
  (let ((builder (gethash "sys" *native-modules*)))
    (setf (gethash "sys" *native-modules*)
          (lambda () (let ((m (funcall builder))) (extend-sys m) m)))))

;;; ---- The rest of the object protocol ------------------------------------

(defun function-code (f)
  "A code object for F: the names and counts introspection asks for."
  (let ((names (coerce (py-function-names f) 'list)))
    (bag "code"
         "co_name" (py-function-name f) "co_qualname" (py-function-qualname f)
         "co_argcount" (py-function-positional f)
         "co_posonlyargcount" 0
         "co_kwonlyargcount" (length (py-function-kwonly f))
         "co_varnames" (coerce (append names
                                       (and (py-function-star f) (list (py-function-star f)))
                                       (and (py-function-dstar f) (list (py-function-dstar f))))
                               'simple-vector)
         "co_flags" (logior (if (py-function-star f) 4 0) (if (py-function-dstar f) 8 0)
                            (if (py-function-generator f) 32 0)
                            (case (py-function-flavor f) (:coroutine 128) (:async-generator 512) (t 0)))
         "co_filename" "" "co_firstlineno" 0 "co_freevars" (vector) "co_cellvars" (vector)
         "co_consts" (vector) "co_names" (vector) "co_code" (make-array 0 :element-type '(unsigned-byte 8))
         "co_nlocals" (length names) "co_stacksize" 0)))

(defun function-attribute (f name)
  (cond ((equal name "__dict__") (namespace-proxy (instance-dict f t) nil))
        ((equal name "__code__") (function-code f))
        ((equal name "__globals__")
         (let ((module (gethash (py-function-module f) *modules*)))
           (if module (namespace-proxy (py-module-globals module) t) (make-dict))))
        ((equal name "__builtins__") (make-dict))
        ((equal name "__closure__") nil)
        ((equal name "__kwdefaults__")
         (let ((defaults (py-function-kwdefaults f)))
           (and defaults
                (let ((d (make-dict)))
                  (loop for (k . v) in defaults do (dict-set d k v))
                  d))))
        ((equal name "__annotations__") (function-annotations f))
        ((equal name "__annotate__") (function-annotate f))
        ((equal name "__type_params__") (vector))
        (t +unbound+)))

(defun type-intrinsic (x name)
  "Attributes every class has that are not in a class dictionary."
  (cond ((equal name "__class__") (py-type-of x))
        ((equal name "__base__") (first (py-type-bases x)))
        ((equal name "__doc__") nil)
        ((equal name "__flags__") (if (eq (py-type-native x) :builtin) #x400 #x200))
        ((equal name "__basicsize__") 16)
        ((member name '("__itemsize__" "__dictoffset__" "__weakrefoffset__" "__firstlineno__") :test #'equal) 0)
        ((equal name "__text_signature__") nil)
        ((equal name "__type_params__") (vector))
        ((equal name "__static_attributes__") (vector))
        (t +unbound+)))

(defun reduce-object (self protocol)
  "object.__reduce_ex__: how copy and pickle rebuild SELF."
  (let ((copyreg (import-module "copyreg")))
    (if (< protocol 2)
        (py-call (py-getattr copyreg "_reduce_ex") self protocol)
        (let ((state (call-attribute self "__getstate__")))
          (vector (py-getattr copyreg "__newobj__") (vector (py-type-of self)) state nil nil)))))

(defun object-state (self)
  (let ((dict (and (py-object-p self) (py-object-dict self))))
    (and dict (plusp (hash-table-count dict))
         (let ((d (make-dict)))
           (maphash (lambda (k v) (unless (char= (char k 0) #\.) (dict-set d k v))) dict)
           d))))

(defun define-object-protocol ()
  (let ((dict (py-type-dict (builtin-type "object"))))
    (flet ((method (name fn) (setf (gethash name dict) (native-method name fn))))
      (dolist (name '("__lt__" "__le__" "__gt__" "__ge__"))
        (method name (lambda (self other) (declare (ignore self other)) :not-implemented)))
      (method "__reduce_ex__" #'reduce-object)
      (method "__reduce__" (lambda (self) (reduce-object self 0)))
      (method "__getstate__" #'object-state)
      (method "__sizeof__" (lambda (self) (declare (ignore self)) 16)))
    (setf (gethash "__subclasshook__" dict)
          (py-classmethod (lambda (cls &rest ignored) (declare (ignore cls ignored)) :not-implemented))))
  (let ((dict (py-type-dict (builtin-type "type"))))
    (flet ((method (name fn) (setf (gethash name dict) (native-method name fn))))
      (method "__instancecheck__" (lambda (cls instance) (bool (instancep instance cls))))
      (method "__subclasscheck__" (lambda (cls sub) (bool (and (py-type-p sub) (subtype-p sub cls)))))
      (method "__or__" (lambda (self other) (make-union self other)))
      (method "__ror__" (lambda (self other) (make-union other self)))
      (method "__sizeof__" (lambda (self) (declare (ignore self)) 400))))
  (let ((dict (py-type-dict (builtin-type "function"))))
    (setf (gethash "__get__" dict)
          (native-method "__get__" (lambda (self instance &optional owner)
                                     (declare (ignore owner))
                                     (if instance (bound-method instance self) self)))
          (gethash "__call__" dict)
          (native-method "__call__" (builtin-lambda "__call__" (args keywords)
                                      (call-general (first args) (rest args) keywords)))))
  (let ((dict (py-type-dict (builtin-type "NoneType"))))
    (setf (gethash "__bool__" dict) (native-method "__bool__" (lambda (self) (declare (ignore self)) :false))))
  (let ((dict (py-type-dict (builtin-type "property"))))
    (let ((m (native-method "__set_name__" (lambda (self owner name) (declare (ignore self owner name)) nil))))
      (setf (native-method-value-type m) t (gethash "__set_name__" dict) m))))

(defun define-mapping-proxy ()
  (setf (gethash "__new__" (py-type-dict (builtin-type "mappingproxy")))
        (py-staticmethod
         (lambda (class mapping)
           (declare (ignore class))
           (cond ((py-namespace-p mapping)
                  (if (hash-table-p (py-namespace-table mapping))
                      (namespace-proxy (py-namespace-table mapping) (py-namespace-cells mapping) t)
                      mapping))
                 ((or (py-list-p mapping) (vectorp mapping) (stringp mapping)
                      (eq (lookup-attribute mapping "keys") +unbound+))
                  (type-fail "mappingproxy() argument must be a mapping, not ~A" (type-name mapping)))
                 (t (namespace-proxy mapping nil t)))))))

(defun define-simple-namespace ()
  (let ((dict (py-type-dict (builtin-type "SimpleNamespace"))))
    (setf (py-type-native (builtin-type "SimpleNamespace")) nil)
    (flet ((method (name fn) (setf (gethash name dict) (native-method name fn)))
           (names (self) (sort (remove-if (lambda (k) (char= (char k 0) #\.))
                                          (ordered-names (instance-dict self t)))
                               #'string<)))
      (setf (gethash "__new__" dict)
            (py-staticmethod (builtin-lambda "__new__" (args keywords) (new-instance (first args)))))
      (method "__init__" (builtin-lambda "__init__" (args keywords)
                           (destructuring-bind (self &optional mapping) args
                             (when mapping
                               (let ((d (make-dict)))
                                 (update-dict d mapping)
                                 (dict-each d (lambda (k v) (setf (instance-slot self k) v)))))
                             (loop for (k . v) in keywords do (setf (instance-slot self k) v))
                             nil)))
      (method "__repr__" (lambda (self)
                           (format nil "~A(~{~A~^, ~})"
                                   (if (eq (py-type-of self) (builtin-type "SimpleNamespace"))
                                       "namespace"
                                       (type-name self))
                                   (mapcar (lambda (k) (format nil "~A=~A" k (py-repr (instance-slot self k))))
                                           (ordered-names (instance-dict self t))))))
      (method "__eq__" (lambda (self other)
                         (if (and (py-object-p other) (subtype-p (py-type-of other) (builtin-type "SimpleNamespace")))
                             (bool (and (equal (names self) (names other))
                                        (every (lambda (k) (py-eq (instance-slot self k) (instance-slot other k)))
                                               (names self))))
                             :not-implemented))))))

;;; X | Y of classes: types.UnionType

(defun union-p (x)
  (and (py-object-p x) (eq (py-object-type x) (builtin-type "UnionType"))))

(defun union-members (x)
  (cond ((union-p x) (coerce (instance-slot x "__args__") 'list))
        ((null x) (list (builtin-type "NoneType")))
        (t (list x))))

(defun union-of (members)
  "The union of MEMBERS: one of them when they are all the same."
  (let ((distinct nil))
    (dolist (m members)
      (dolist (x (union-members m)) (pushnew x distinct :test #'py-eq)))
    (if (null (cdr distinct))
        (first distinct)
        (bag "UnionType" "__args__" (coerce (nreverse distinct) 'simple-vector)))))

(defun make-union (a b)
  ;; X | Y: classes, None, other unions and objects that describe types.
  (if (notevery (lambda (x) (or (null x) (py-type-p x) (union-p x) (py-object-p x))) (list a b))
      :not-implemented
      (union-of (list a b))))

(defun define-union-type ()
  (let* ((type (builtin-type "UnionType")) (dict (py-type-dict type)))
    ;; typing.Union and types.UnionType are this class.
    (setf (py-type-name type) "Union" (py-type-module type) "typing")
    (flet ((method (name fn) (setf (gethash name dict) (native-method name fn))))
      (method "__or__" #'make-union)
      (method "__ror__" (lambda (self other) (make-union other self)))
      (method "__repr__" (lambda (self)
                           (format nil "~{~A~^ | ~}"
                                   (map 'list (lambda (m)
                                                (cond ((eq m (builtin-type "NoneType")) "None")
                                                      ((py-type-p m) (qualified-name m))
                                                      (t (py-repr m))))
                                        (instance-slot self "__args__")))))
      (method "__eq__" (lambda (self other)
                         (if (union-p other)
                             (bool (and (subsetp (union-members self) (union-members other) :test #'py-eq)
                                        (subsetp (union-members other) (union-members self) :test #'py-eq)))
                             :not-implemented)))
      (method "__hash__" (lambda (self)
                           (reduce #'logxor (mapcar #'py-hash (union-members self)))))
      (method "__getitem__" (lambda (self item) (typing-helper "_union_getitem" self item)))
      (method "__mro_entries__" (lambda (self bases)
                                  (declare (ignore self bases))
                                  (type-fail "Cannot subclass typing.Union")))
      (method "__instancecheck__" (lambda (self x) (py-isinstance x (instance-slot self "__args__"))))
      (method "__subclasscheck__" (lambda (self x) (py-issubclass x (instance-slot self "__args__")))))
    (setf (gethash "__parameters__" dict)
          (py-property (lambda (self) (typing-helper "_parameters" (instance-slot self "__args__"))))
          (gethash "__origin__" dict) (py-property (lambda (self) (py-type-of self)))
          ;; Union[X, Y] and Optional[X].
          (gethash "__class_getitem__" dict)
          (py-classmethod (lambda (class items)
                            (declare (ignore class))
                            (union-of (if (simple-vector-p items) (coerce items 'list) (list items))))))))

;;; list[int]: types.GenericAlias, which lib/_typing.py defines

(defun generic-alias (class item)
  (typing-helper "GenericAlias" class item))

(defun define-generic-aliases ()
  ;; type[int] is handled where classes are subscripted: every class is
  ;; an instance of type and would inherit a method put there.
  (dolist (name '("list" "tuple" "dict" "set" "frozenset"))
    (setf (gethash "__class_getitem__" (py-type-dict (builtin-type name)))
          (py-classmethod #'generic-alias))))
