;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Native versions of extension modules that are compiled into CPython
;;; itself, so there is no shared object for the C-API adapter to load.
;;; CPython's own Python library imports them by these names.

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
    (setf (gethash "real" dict) (py-property #'realpart)
          (gethash "imag" dict) (py-property #'imagpart)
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
                              (let ((i (normalize-index (check-index index) (length self) "bytearray")))
                                (replace self self :start1 i :start2 (1+ i))
                                (decf (fill-pointer self)))
                              nil))
      (method "append" (lambda (self value) (vector-push-extend (check-index value) self) nil))
      (method "extend" (lambda (self values)
                         (loop for b across (octets-from values) do (vector-push-extend b self))
                         nil))
      (method "clear" (lambda (self) (setf (fill-pointer self) 0) nil))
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
  ;; memoryview: a read-only view of the bytes of an object.
  (let ((dict (py-type-dict (builtin-type "memoryview"))))
    (setf (py-type-native (builtin-type "memoryview")) nil)
    (setf (gethash "__new__" dict)
          (py-staticmethod (lambda (class object)
                             (let ((octets (native-value object)))
                               (unless (typep octets '(vector (unsigned-byte 8)))
                                 (type-fail "memoryview: a bytes-like object is required, not '~A'" (type-name object)))
                               (let ((view (new-instance class)))
                                 (setf (instance-slot view "obj") object)
                                 view)))))
    (flet ((method (name fn) (setf (gethash name dict) (native-method name fn)))
           (octets (self) (native-value (instance-slot self "obj"))))
      (method "tobytes" (lambda (self) (copy-seq (coerce (octets self) '(simple-array (unsigned-byte 8) (*))))))
      ;; cast(format) views the bytes as unsigned integers of 1, 2, 4 or 8 bytes.
      (method "cast" (lambda (self format &rest shape)
                       (declare (ignore shape))
                       (let ((view (new-instance (py-type-of self)))
                             (size (cond ((member format '("B" "b" "c") :test #'equal) 1)
                                         ((member format '("H" "h") :test #'equal) 2)
                                         ((member format '("I" "i") :test #'equal) 4)
                                         ((member format '("L" "l" "Q" "q" "N" "n" "P") :test #'equal) 8)
                                         (t (py-error "ValueError" "memoryview: destination format must be a native single character format")))))
                         (setf (instance-slot view "obj") (instance-slot self "obj")
                               (instance-slot view ".format") format
                               (instance-slot view ".size") size)
                         view)))
      (method "tolist" (lambda (self)
                         (let ((size (instance-slot self ".size" 1)) (data (octets self)))
                           (if (= size 1)
                               (make-list-from (coerce data 'list))
                               (make-list-from
                                (loop for i from 0 below (length data) by size
                                      collect (loop for j from 0 below size
                                                    sum (ash (aref data (+ i j)) (* 8 j)))))))))
      (method "__len__" (lambda (self) (floor (length (octets self)) (instance-slot self ".size" 1))))
      (method "__getitem__" (lambda (self key) (get-item (octets self) key)))
      (method "__iter__" (lambda (self) (py-iter (octets self))))
      (method "__eq__" (lambda (self other)
                         (bool (py-eq (octets self) (native-value (if (and (py-object-p other) (instance-slot other "obj"))
                                                                    (instance-slot other "obj") other))))))
      (method "release" (lambda (self) (declare (ignore self)) nil))
      (method "__enter__" (lambda (self) self))
      (method "__exit__" (lambda (self &rest ignored) (declare (ignore self ignored)) nil))
      (setf (gethash "nbytes" dict) (py-property (lambda (self) (length (octets self))))
            (gethash "readonly" dict) (py-property (lambda (self) (bool (not (py-object-p (instance-slot self "obj"))))))
            (gethash "format" dict) (py-property (lambda (self) (instance-slot self ".format" "B")))
            (gethash "itemsize" dict) (py-property (lambda (self) (instance-slot self ".size" 1)))
            (gethash "ndim" dict) (py-property (lambda (self) (declare (ignore self)) 1))))))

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

(defun define-more-builtins ()
  (define-object-protocol)
  (define-simple-namespace)
  (define-union-type)
  (define-mapping-proxy)
  (define-complex-type)
  (define-bytes-extras)
  (define-bytearray-type)
  (dolist (name '("complex" "bytearray" "memoryview"))
    (bind-builtin name (builtin-type name)))
  (bind-builtin "compile" #'py-compile)
  (bind-builtin "exec" #'py-exec)
  (bind-builtin "eval" #'py-eval)
  (bind-builtin "__import__" #'py-import)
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
        ((equal name "__annotations__")
         (or (gethash "__annotations__" (instance-dict f t))
             (setf (gethash "__annotations__" (instance-dict f t)) (make-dict))))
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
        ((equal name "__annotations__")
         (setf (gethash "__annotations__" (py-type-dict x)) (make-dict)))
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

(defun make-union (a b)
  (if (notevery (lambda (x) (or (null x) (py-type-p x) (union-p x) (py-object-p x))) (list a b))
      :not-implemented
      (let ((members nil))
        (dolist (m (append (union-members a) (union-members b)))
          (pushnew m members :test #'py-eq))
        (if (null (cdr members))
            (first members)
            (bag "UnionType" "__args__" (coerce (nreverse members) 'simple-vector))))))

(defun define-union-type ()
  (let ((dict (py-type-dict (builtin-type "UnionType"))))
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
      (method "__getitem__" (lambda (self item) (declare (ignore item)) self))
      (method "__instancecheck__" (lambda (self x) (py-isinstance x (instance-slot self "__args__"))))
      (method "__subclasscheck__" (lambda (self x) (py-issubclass x (instance-slot self "__args__")))))
    (setf (gethash "__parameters__" dict) (vector))))
