;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-FFI, the foreign interface Evergreen c0926876 lib/boot.lisp
;;; provides and the pinned CFFI backend uses (docs/developer/ffi.md). Lisp
;;; marshals every value to raw bits here; EGCL-PRIM:FOREIGN-OPERATION
;;; moves bits between Lisp integers, C memory and C registers. Its
;;; operation codes are documented in runtime/src/code/ffi.rs.
;;;
;;; Callbacks need Linux x86-64, AArch64, s390x or ppc64le, or Windows x86-64; elsewhere
;;; MAKE-CALLBACK signals FFI-ERROR.

(in-package :egcl-ffi)

(define-condition ffi-error (simple-error) ())

(defun %ffi-error (control &rest arguments)
  (error 'ffi-error :format-control control :format-arguments arguments))

;;; Types

;;; The running target's C ABI, which the runtime reports, as the vector
;;; #(sizeof(long) sizeof(wchar_t) sizeof(size_t) char-signed-p). Read
;;; once per process: an image may be restored on another target.
(defvar *abi* nil)
(defvar *process* (list nil))

;; A symbol and its derived pointers share a lifetime. An explicit
;; lookup belongs to one open handle, even if the loader reused it.
;; Default lookups may refer to any globally visible library.
(defstruct lifetime (process *process*) (live t) (active 0))
(defvar *namespace* (make-lifetime))
(defvar *loader-lock* (egcl-thread:make-mutex :name "FFI loader"))

(defun %check-lifetime (lifetime)
  (unless (eq *process* (lifetime-process lifetime))
    (%ffi-error "Foreign address belongs to a previous process"))
  (unless (lifetime-live lifetime)
    (%ffi-error "Foreign address is no longer live")))

(defun %abi ()
  (or *abi* (setf *abi* (egcl-prim:foreign-operation 15))))

(defun foreign-abi-info ()
  "A plist describing the C ABI of the running target: the sizes in bytes
of long, wchar_t and size_t, and whether plain char is signed."
  (let ((abi (%abi)))
    (list :long-size (svref abi 0) :wchar-t-size (svref abi 1)
          :size-t-size (svref abi 2) :char-signed (and (svref abi 3) t))))

;;; A type code is a byte: the size in bytes, plus 16 for a signed
;;; integer and 32 for a float or double. The second value says how
;;; Lisp converts the bits. Types whose width varies between C ABIs take
;;; it from the runtime. :CHAR is signed, as in CFFI, whatever C's plain
;;; char is; FOREIGN-ABI-INFO reports that.
(defun %type-code (type)
  (case (if (keywordp type) type
            (and (symbolp type) (intern (symbol-name type) :keyword)))
    (:void (values 0 :void))
    ((:char :int8 :signed-char) (values 17 :integer))
    ((:uchar :uint8 :unsigned-char) (values 1 :integer))
    ((:short :int16) (values 18 :integer))
    ((:ushort :uint16 :unsigned-short) (values 2 :integer))
    ((:int :int32) (values 20 :integer))
    ((:uint :uint32 :unsigned-int) (values 4 :integer))
    ((:long-long :int64) (values 24 :integer))
    ((:unsigned-long-long :uint64) (values 8 :integer))
    (:long (values (+ 16 (svref (%abi) 0)) :integer))
    ((:ulong :unsigned-long) (values (svref (%abi) 0) :integer))
    ((:size-t :uintptr-t) (values (svref (%abi) 2) :integer))
    ((:ssize-t :intptr-t :ptrdiff-t) (values (+ 16 (svref (%abi) 2)) :integer))
    (:wchar-t (values (svref (%abi) 1) :integer))
    (:float (values 36 :float))
    (:double (values 40 :double))
    ((:pointer :string) (values 8 :pointer))
    (t (%ffi-error "Unknown foreign type ~S" type))))

;;; An aggregate descriptor is (:STRUCT field ...), (:PACKED-STRUCT
;;; field ...) or (:UNION member ...), where each field is a scalar type
;;; or another descriptor. Return its size, alignment and scalar leaves
;;; as (offset . code), in order. Fields take their natural alignment
;;; unless packed, and every scalar is aligned to its size on the
;;; supported ABIs. This matches Evergreen's layout, which the pinned
;;; CFFI backend checks against its own.
(defun %layout (type &optional (depth 0))
  (when (> depth 64) (%ffi-error "Foreign aggregate nesting exceeds 64 levels"))
  (if (not (consp type))
      (let* ((code (%type-code type)) (size (logand code 15)))
        (values size (max 1 size) (if (zerop size) nil (list (cons 0 code)))))
      (let ((kind (car type)) (fields (cdr type))
            (size 0) (alignment 1) (leaves nil))
        (unless (member kind '(:struct :packed-struct :union))
          (%ffi-error "Unknown foreign aggregate ~S" kind))
        (unless (and fields (list-length fields))
          (%ffi-error "A foreign ~A needs a proper list of fields" kind))
        (dolist (field fields)
          (multiple-value-bind (field-size field-alignment field-leaves)
              (%layout field (1+ depth))
            (when (zerop field-size) (%ffi-error "VOID is not a field type"))
            (let* ((align (if (eq kind :packed-struct) 1 field-alignment))
                   (offset (if (eq kind :union) 0 (* align (ceiling size align)))))
              (setf alignment (max alignment align)
                    size (max size (+ offset field-size)))
              (dolist (leaf field-leaves)
                (push (cons (+ offset (car leaf)) (cdr leaf)) leaves)))))
        (values (* alignment (ceiling size alignment)) alignment (nreverse leaves)))))

(defun foreign-type-size (type) (values (%layout type)))

(defun foreign-type-alignment (type) (nth-value 1 (%layout type)))

;;; Pointers

;;; OWNER is the identity of the FOREIGN-ALLOC block the pointer came
;;; from, which bounds its accesses and detects use after free. Pointers
;;; from MAKE-POINTER, foreign memory or C calls have none: their caller
;;; vouches for the address.
(defstruct (foreign-pointer (:constructor %make-pointer (address owner &optional lifetime))
                            (:predicate pointerp) (:copier nil))
  (address 0 :read-only t)
  (owner nil :read-only t)
  (lifetime nil :read-only t))

(defmethod print-object ((pointer foreign-pointer) stream)
  (print-unreadable-object (pointer stream :type t)
    (format stream "#X~8,'0X" (foreign-pointer-address pointer))))

(defun %address (value)
  (unless (typep value '(integer 0 18446744073709551615))
    (error 'type-error :datum value :expected-type '(unsigned-byte 64)))
  value)

(defun %pointer (value)
  (unless (pointerp value)
    (error 'type-error :datum value :expected-type 'foreign-pointer))
  value)

(defun make-pointer (address) (%make-pointer (%address address) nil))
(defun pointer-address (pointer)
  (let ((lifetime (foreign-pointer-lifetime (%pointer pointer))))
    (when lifetime (%check-lifetime lifetime))
    (foreign-pointer-address pointer)))
(defun pointer-eq (a b) (= (pointer-address a) (pointer-address b)))
(defun null-pointer () (%make-pointer 0 nil))
(defun null-pointer-p (pointer) (zerop (pointer-address pointer)))

(defun inc-pointer (pointer bytes)
  (unless (integerp bytes) (error 'type-error :datum bytes :expected-type 'integer))
  (%make-pointer (ldb (byte 64 0) (+ (pointer-address pointer) bytes))
                 (foreign-pointer-owner pointer) (foreign-pointer-lifetime pointer)))

;;; Memory

;; Keep the vector reachable even when the caller retains only an
;; integer address. Derived pointers share both bounds and lifetime.
(defstruct (vector-lease (:constructor %lease (vector base end)))
  vector base end)

(defun foreign-alloc (bytes)
  (unless (typep bytes '(integer 0 #.most-positive-fixnum))
    (error 'type-error :datum bytes :expected-type 'unsigned-byte))
  (let ((owner (egcl-prim:foreign-operation 0 bytes)))
    (unless owner (%ffi-error "Cannot allocate ~D bytes of foreign memory" bytes))
    (%make-pointer (egcl-prim:foreign-operation 1 owner) owner)))

(defun foreign-free (pointer)
  (let ((address (pointer-address pointer))
        (owner (foreign-pointer-owner pointer)))
    (cond ((vector-lease-p owner) (%ffi-error "Cannot free borrowed vector storage"))
          ((zerop address) nil)
          (owner
           (let ((base (egcl-prim:foreign-operation 1 owner)))
             (unless base (%ffi-error "Foreign memory at #x~X is already freed" address))
             (unless (eql address base)
               (%ffi-error "#x~X is not the start of a foreign allocation" address)))
           (egcl-prim:foreign-operation 2 owner)
           nil)
          ((egcl-prim:foreign-operation 10 address) nil)
          (t (%ffi-error "#x~X was not allocated by FOREIGN-ALLOC or is already freed" address)))))

;;; The address of BYTES at OFFSET from POINTER, checked against its
;;; allocation when it has one.
(defun %access (pointer offset bytes)
  (unless (integerp offset) (error 'type-error :datum offset :expected-type 'integer))
  (let* ((owner (foreign-pointer-owner (%pointer pointer)))
         (address (+ (pointer-address pointer) offset)))
    (cond ((vector-lease-p owner)
           (unless (and (<= (vector-lease-base owner) address)
                        (<= (+ address bytes) (vector-lease-end owner)))
             (%ffi-error "Access of ~D bytes at #x~X is outside the borrowed vector" bytes address)))
          (owner
           (unless (egcl-prim:foreign-operation 3 owner address bytes)
             (%ffi-error "Access of ~D bytes at #x~X is outside a live foreign allocation"
                         bytes address)))
          ((< address 4096)
           (%ffi-error "Access of ~D bytes at invalid address #x~X" bytes address)))
    address))

(defun %bits-value (kind bits)
  (case kind
    (:float (egcl-prim:bits-single bits))
    (:double (egcl-prim:words-double (ldb (byte 32 0) bits) (ash bits -32)))
    (:pointer (%make-pointer bits nil))
    (:void nil)
    (t bits)))

(defun %value-bits (kind code value)
  (case kind
    (:integer
     ;; Constant type specifiers: building one per call cost ~0.5 us an argument.
     (unless (if (logbitp 4 code)
                 (case (logand code 15)
                   (1 (typep value '(signed-byte 8))) (2 (typep value '(signed-byte 16)))
                   (4 (typep value '(signed-byte 32))) (t (typep value '(signed-byte 64))))
                 (case (logand code 15)
                   (1 (typep value '(unsigned-byte 8))) (2 (typep value '(unsigned-byte 16)))
                   (4 (typep value '(unsigned-byte 32))) (t (typep value '(unsigned-byte 64)))))
       (error 'type-error :datum value
                          :expected-type (list (if (logbitp 4 code) 'signed-byte 'unsigned-byte)
                                               (* 8 (logand code 15)))))
     value)
    (:float
     (unless (realp value) (error 'type-error :datum value :expected-type 'real))
     (egcl-prim:single-bits (coerce value 'single-float)))
    (:double
     (unless (realp value) (error 'type-error :datum value :expected-type 'real))
     (let ((x (coerce value 'double-float)))
       (logior (ash (egcl-prim:double-high x) 32) (egcl-prim:double-low x))))
    (:pointer
     (cond ((null value) 0)
           ((pointerp value) (pointer-address value))
           (t (%address value))))
    (t (%ffi-error "VOID has no value"))))

(defun mem-ref (pointer type &optional (offset 0))
  (multiple-value-bind (code kind) (%type-code type)
    (when (eq kind :void) (%ffi-error "Cannot read a VOID"))
    (%bits-value kind (egcl-prim:foreign-operation
                       4 (%access pointer offset (logand code 15)) code))))

(defun mem-set (value pointer type &optional (offset 0))
  (multiple-value-bind (code kind) (%type-code type)
    (when (eq kind :void) (%ffi-error "Cannot write a VOID"))
    (let ((bits (%value-bits kind code value)))
      (egcl-prim:foreign-operation 5 (%access pointer offset (logand code 15)) code bits))
    value))

(defun (setf mem-ref) (value pointer type &optional (offset 0))
  (mem-set value pointer type offset))

;;; Shareable vectors

(defun make-shareable-byte-vector (size)
  "Return a zero-filled simple octet vector with nonmoving storage."
  (unless (and (integerp size) (<= 0 size) (< size array-dimension-limit))
    (error 'type-error :datum size :expected-type `(integer 0 (,array-dimension-limit))))
  (egcl-prim:foreign-operation 26 size))

(defun %call-with-borrowed-vector (vector address bytes function)
  (let ((owner (%lease vector address (+ address bytes)))
        (life (make-lifetime)))
    (unwind-protect
         (funcall function (%make-pointer address owner life))
      (setf (lifetime-live life) nil (vector-lease-vector owner) nil))))

;; Keep the allocation private so the borrower cannot free it before
;; copy-back. Invalidate derived pointers even on a nonlocal exit.
(defun %call-with-vector-copy (vector type function)
  (let* ((size (foreign-type-size type))
         (n (length vector))
         (pointer (foreign-alloc (* n size)))
         (ready nil))
    (unwind-protect
         (progn
           (dotimes (i n) (mem-set (aref vector i) pointer type (* i size)))
           (setf ready t)
           (%call-with-borrowed-vector vector (pointer-address pointer) (* n size) function))
      (unwind-protect
           (when ready
             (dotimes (i n) (setf (aref vector i) (mem-ref pointer type (* i size)))))
        (foreign-free pointer)))))

(defun %call-with-vector-data (vector type function)
  (multiple-value-bind (code kind) (when (symbolp type) (%type-code type))
    ;; Pointers share an integer width but require a different conversion.
    (let ((address (and code (not (eq kind :pointer))
                        (egcl-prim:foreign-operation 27 vector code))))
      (if address
          (%call-with-borrowed-vector vector address (* (length vector) (logand code 15)) function)
          (%call-with-vector-copy vector type function)))))

(defmacro with-pointer-to-vector-data ((pointer vector &optional (type :unsigned-char)) &body body)
  "Borrow native storage or copy in and out. POINTER is valid only during BODY."
  `(%call-with-vector-data ,vector ,type (lambda (,pointer) ,@body)))

;;; Libraries

;;; HANDLE is the loader's handle, or NIL for a library embedded in the
;;; image, which the runtime knows by NAME. A saved image keeps the
;;; record but not the library: load it again in the new process.
(defstruct (foreign-library (:constructor %make-library (name handle)) (:copier nil))
  name handle (lifetime (make-lifetime)))

(defun foreign-library-open (library)
  (let ((life (foreign-library-lifetime library)))
    (and (eq *process* (lifetime-process life)) (lifetime-live life))))

(defmethod print-object ((library foreign-library) stream)
  (print-unreadable-object (library stream :type t)
    (format stream "~S~:[ closed~;~]" (foreign-library-name library)
            (foreign-library-open library))))

(defun load-foreign-library (path)
  (let* ((name (if (pathnamep path) (namestring path) path))
         (embedded (progn (unless (stringp name)
                            (error 'type-error :datum path :expected-type '(or string pathname)))
                          (when (embedded-foreign-library-p name)
                            (load-embedded-library name)))))
    (if embedded
        (%make-library embedded nil)
        (let ((handle (egcl-prim:foreign-operation 6 name)))
          (when (stringp handle) (%ffi-error "Cannot load ~A: ~A" name handle))
          (%make-library name handle)))))

(defun %open-library (library)
  (unless (foreign-library-p library)
    (error 'type-error :datum library :expected-type 'foreign-library))
  (unless (foreign-library-open library)
    (%ffi-error "Foreign library ~A is closed" (foreign-library-name library)))
  library)

(defun close-foreign-library (library)
  (egcl-thread:with-mutex (*loader-lock*)
    (%open-library library)
    (let ((handle (foreign-library-handle library))
          (life (foreign-library-lifetime library)))
      (when (or (plusp (lifetime-active life))
                (and handle (plusp (lifetime-active *namespace*))))
        (%ffi-error "Cannot close ~A during a foreign call" (foreign-library-name library)))
      (when handle
        (let ((reply (egcl-prim:foreign-operation 7 handle)))
          (when (stringp reply)
            (%ffi-error "Cannot close ~A: ~A" (foreign-library-name library) reply)))
        (setf (lifetime-live *namespace*) nil *namespace* (make-lifetime)))
      (setf (lifetime-live life) nil)
      t)))

(defun foreign-symbol-pointer (name &optional library)
  (unless (stringp name) (error 'type-error :datum name :expected-type 'string))
  (egcl-thread:with-mutex (*loader-lock*)
    (let ((address
            (cond ((null library) (egcl-prim:foreign-operation 8 0 name))
                  ((foreign-library-handle (%open-library library))
                   (egcl-prim:foreign-operation 8 (foreign-library-handle library) name))
                  (t (egcl-prim:foreign-operation 11 (foreign-library-name library) name)))))
      (unless address
        (if library
            (%ffi-error "Foreign symbol ~A not found in ~A" name (foreign-library-name library))
            (%ffi-error "Foreign symbol ~A not found" name)))
      (%make-pointer address nil (if library (foreign-library-lifetime library) *namespace*)))))

;;; Calls

;;; The descriptor runtime/src/code/ffi.rs decodes: result code, 16-bit
;;; fixed count or #xFFFF, a reserved byte, then each argument's code and
;;; its 64 little-endian bits.
(defun %descriptor (result-code argument-types arguments fixed-count)
  (let* ((n (length argument-types))
         (octets (make-array (+ 4 (* 9 n)) :element-type '(unsigned-byte 8)))
         (fixed (if fixed-count fixed-count #xffff)))
    (setf (aref octets 0) result-code
          (aref octets 1) (ldb (byte 8 0) fixed)
          (aref octets 2) (ldb (byte 8 8) fixed))
    (let ((at 4))
      (loop for type in argument-types
            for value in arguments
            do (multiple-value-bind (code kind) (%type-code type)
                 (when (eq kind :void) (%ffi-error "VOID is not an argument type"))
                 (let ((bits (%value-bits kind code value)))
                   (setf (aref octets at) code)
                   ;; Shift and mask: a computed LDB byte spec is 3x slower here.
                   (dotimes (k 8)
                     (setf (aref octets (+ at 1 k)) (logand (ash bits (* -8 k)) 255)))
                   (incf at 9)))))
    octets))

;;; errno as this thread's last FOREIGN-CALL or FOREIGN-CALL-BUFFERED left
;;; it. The runtime saves it as the call returns, before the collector or
;;; any runtime code can change it.
(defun foreign-last-error ()
  "Return errno as the current thread's last foreign call left it."
  (egcl-prim:foreign-operation 14))

(defun (setf foreign-last-error) (code)
  "Set the saved errno of the current thread to CODE. The next foreign call
starts with errno set to CODE."
  (check-type code (signed-byte 32))
  (egcl-prim:foreign-operation 14 code))

;; Reserve the target until even a deferred call has returned. Never
;; hold the loader mutex across C, which can call Lisp again.
(defun %call-target (operation pointer descriptor)
  (let ((life (foreign-pointer-lifetime pointer)))
    (if life
        (progn
          (egcl-thread:with-mutex (*loader-lock*)
            (%check-lifetime life)
            (incf (lifetime-active life)))
          (unwind-protect
               (%native-result (%foreign-enter operation (foreign-pointer-address pointer) descriptor))
            (egcl-thread:with-mutex (*loader-lock*) (decf (lifetime-active life)))))
        (%native-result (%foreign-enter operation (pointer-address pointer) descriptor)))))

(defun foreign-call (pointer return-type argument-types arguments &optional fixed-count)
  (unless (and (listp argument-types) (listp arguments)
               (list-length argument-types)
               (eql (list-length argument-types) (list-length arguments)))
    (%ffi-error "Foreign call argument types and arguments must be proper lists of the same length"))
  (unless (or (null fixed-count) (typep fixed-count `(integer 0 ,(length argument-types))))
    (%ffi-error "Fixed argument count ~S does not fit ~S" fixed-count argument-types))
  (let ((function (pointer-address pointer)))
    (when (zerop function) (%ffi-error "Foreign call through a null pointer"))
    (multiple-value-bind (code kind) (%type-code return-type)
      (let ((bits (%call-target 9 pointer (%descriptor code argument-types arguments fixed-count))))
        (%check-callbacks)
        (%bits-value kind bits)))))

;;; Every foreign call is made from this body, which holds nothing it
;;; needs after the call: a callback runs Lisp nested at its caller's
;;; call site (runtime/src/code/callback.rs), so a collection there does
;;; not update this frame.
(declaim (notinline %foreign-enter))
(defun %foreign-enter (operation function descriptor)
  (egcl-prim:foreign-operation operation function descriptor))

;;; A callback the last foreign call entered failed, so C saw a zero
;;; result: report it in the calling Lisp code.
(defun %check-callbacks ()
  (let ((text (egcl-prim:foreign-operation 25)))
    (when text (%ffi-error "A foreign callback failed: ~A" text))))

;;; While other threads run, the runtime defers a foreign call to this
;;; thread's next park and answers NIL. The thread then yields, so the
;;; call runs with its roots published and collections need not wait,
;;; and fetches the result.
(defun %native-result (value)
  (if value
      value
      (progn (egcl-thread:thread-yield)
             (egcl-prim:foreign-operation 13))))

;;; The descriptor of runtime operation 12: a header like %DESCRIPTOR's,
;;; then the result and each argument as its code (#xFF for an aggregate)
;;; and the address of its storage. An aggregate adds its size, alignment,
;;; leaf count and each leaf's offset and code.
(defun %buffered-descriptor (fixed-count entries)
  (let ((bytes nil) (fixed (if fixed-count fixed-count #xffff)))
    (flet ((put (value n)
             (dotimes (k n) (push (ldb (byte 8 (* 8 k)) value) bytes))))
      (put 0 1) (put fixed 2) (put 0 1)
      (loop for (type address) in entries
            do (multiple-value-bind (size alignment leaves) (%layout type)
                 (cond ((consp type)
                        (put #xff 1) (put address 8)
                        (put size 4) (put alignment 4) (put (length leaves) 4)
                        (loop for (offset . code) in leaves do (put offset 4) (put code 1)))
                       (t (put (if (zerop size) 0 (%type-code type)) 1) (put address 8))))))
    (let ((octets (make-array (length bytes) :element-type '(unsigned-byte 8))))
      (loop for i downfrom (1- (length bytes)) for byte in bytes
            do (setf (aref octets i) byte))
      octets)))

;;; Each argument and the result live in foreign storage, so aggregates
;;; pass by value under the target's rules. Return RESULT-BUFFER, or NIL
;;; for a void result.
(defun foreign-call-buffered (pointer return-type argument-types argument-buffers result-buffer
                              &optional fixed-count)
  (unless (and (listp argument-types) (listp argument-buffers)
               (list-length argument-types)
               (eql (list-length argument-types) (list-length argument-buffers)))
    (%ffi-error "Foreign call argument types and buffers must be proper lists of the same length"))
  (unless (or (null fixed-count) (typep fixed-count `(integer 0 ,(length argument-types))))
    (%ffi-error "Fixed argument count ~S does not fit ~D arguments" fixed-count (length argument-types)))
  (let ((function (pointer-address pointer))
        (result-size (foreign-type-size return-type)))
    (when (zerop function) (%ffi-error "Foreign call through a null pointer"))
    (let ((entries
            (cons (list return-type (if (zerop result-size) 0 (%access result-buffer 0 result-size)))
                  (loop for type in argument-types
                        for buffer in argument-buffers
                        collect (let ((size (foreign-type-size type)))
                                  (when (zerop size) (%ffi-error "VOID is not an argument type"))
                                  (list type (%access buffer 0 size)))))))
      (%call-target 12 pointer (%buffered-descriptor fixed-count entries))
      (%check-callbacks)
      (if (zerop result-size) nil result-buffer))))

;;; Callbacks

;;; The runtime owns each callback's C entry and names it by a small
;;; integer; this table keeps the Lisp side, and the function, alive
;;; until FREE-CALLBACK. Entries are per process: a restored image makes
;;; new ones for the callbacks it saved.
(defstruct (foreign-callback (:constructor %make-foreign-callback
                                 (function return-type argument-types))
                             (:copier nil))
  function return-type argument-types (id nil) lifetime)

;; Dispatch only reads the synchronized table. Serializing the native
;; operations with publication and retirement also protects an ID from
;; being freed between a live check and use. No lock spans user code.
(defvar *callbacks* (make-hash-table :test 'eql :synchronized t))

(defun %callback-codes (return-type argument-types)
  (flet ((scalar (type)
           (when (consp type) (%ffi-error "Callbacks take and return scalar types only, not ~S" type))
           (%type-code type)))
    (let ((codes (make-array (length argument-types) :element-type '(unsigned-byte 8))))
      (loop for type in argument-types for i from 0
            do (let ((code (scalar type)))
                 (when (zerop code) (%ffi-error "VOID is not an argument type"))
                 (setf (aref codes i) code)))
      (values (scalar return-type) codes))))

(defun %register-callback (callback)
  (multiple-value-bind (result codes)
      (%callback-codes (foreign-callback-return-type callback)
                       (foreign-callback-argument-types callback))
    (egcl-thread:with-mutex (*loader-lock*)
      (let ((id (egcl-prim:foreign-operation 16 result codes)))
        (unless id (%ffi-error "Foreign callbacks are not supported on this target"))
        (setf (foreign-callback-id callback) id
              (foreign-callback-lifetime callback) (make-lifetime)
              (gethash id *callbacks*) callback)))))

(defun %restore-foreign-state ()
  ;; A restored application enters %RESUME-IMAGE directly, bypassing
  ;; the REPL entry that registers the dispatcher with each invocation.
  (egcl-prim::library-helper "%INSTALL-ARITY-SIGNALLER")
  (setf *abi* nil *process* (list nil) *namespace* (make-lifetime))
  (let ((saved (loop for callback being the hash-values of *callbacks* collect callback)))
    (clrhash *callbacks*)
    (mapc #'%register-callback saved)))

(defvar egcl-ext::*restore-foreign-state* #'%restore-foreign-state)

(defun make-callback (function return-type argument-types)
  (check-type function function)
  (unless (and (listp argument-types) (list-length argument-types))
    (error 'type-error :datum argument-types :expected-type 'list))
  (let ((callback (%make-foreign-callback function return-type (copy-list argument-types))))
    (%register-callback callback)
    callback))

(defun %live-callback (callback)
  (check-type callback foreign-callback)
  (or (foreign-callback-id callback) (%ffi-error "~S has been freed" callback)))

(defun callback-pointer (callback)
  (egcl-thread:with-mutex (*loader-lock*)
    (%make-pointer (or (egcl-prim:foreign-operation 17 (%live-callback callback))
                       (%ffi-error "~S has no C entry" callback))
                   nil (foreign-callback-lifetime callback))))

(defun free-callback (callback)
  (egcl-thread:with-mutex (*loader-lock*)
    (let ((id (%live-callback callback))
          (life (foreign-callback-lifetime callback)))
      (when (or (plusp (lifetime-active life))
                (eql (egcl-prim:foreign-operation 18 id) 0))
        (%ffi-error "Cannot free ~S while it runs" callback))
      (remhash id *callbacks*)
      (setf (lifetime-live life) nil (foreign-callback-id callback) nil)
      nil)))

(defun callback-error (callback)
  "Return and clear the text of CALLBACK's latest failure, or NIL."
  (egcl-thread:with-mutex (*loader-lock*)
    (egcl-prim:foreign-operation 19 (%live-callback callback))))

(defun %condition-text (condition)
  (or (ignore-errors (princ-to-string condition))
      (ignore-errors (princ-to-string (type-of condition)))
      "a Lisp error"))

;;; The runtime enters this, nested, for each call of a callback. Word 0
;;; at ADDRESS receives the result, words 1.. hold the C arguments as
;;; raw bits. Answer 1 once the result is stored; anything else, including
;;; an attempt to leave by THROW or RETURN-FROM (which cannot cross the C
;;; frames and so signals here), records the failure and answers NIL, and
;;; C gets a zero result.
;;; EGCL-JS passes the address 0 (lisp/javascript.lisp).
#+wasm64 (defvar *javascript-dispatch* nil)
(defun %callback-dispatch (id address)
  #+wasm64
  (when (eql address 0)
    (return-from %callback-dispatch (funcall *javascript-dispatch* id)))
  (let ((callback (gethash id *callbacks*)))
    (handler-case
        (let* ((buffer (make-pointer address))
               (arguments (loop for type in (foreign-callback-argument-types callback)
                                for offset from 8 by 8
                                collect (mem-ref buffer type offset)))
               (value (apply (foreign-callback-function callback) arguments))
               (type (foreign-callback-return-type callback)))
          (unless (eql (%type-code type) 0)
            (mem-set value buffer type 0))
          1)
      (serious-condition (condition)
        (egcl-prim:foreign-operation 19 id (%condition-text condition))
        nil))))

;;; Each invocation registers this with the runtime (%INSTALL-ARITY-SIGNALLER).
(defvar *callback-dispatch* #'%callback-dispatch)

(export '(foreign-last-error foreign-abi-info) :egcl-ffi)
