;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :egcl-ports (:use :cl))
(in-package :egcl-ports)

;;; Compare-and-swap. CAR, CDR, FIRST, REST and SVREF use a hardware
;;; compare-exchange on the field, atomic even against plain stores from
;;; other threads, and return the value observed: the swap happened
;;; exactly when it is EQ to OLD. Place subforms, OLD and NEW are each
;;; evaluated once, in that order. Other places still serialize through
;;; one lock, which is not atomic against plain stores.
(defvar *cas-lock* (egcl-thread:make-mutex :name "CAS" :recursive t))

(defun atomic-place (place env)
  ;; (kind object index) for a hardware compare-exchange, or NIL.
  (declare (ignore env))
  (progn
    (when (consp place)
      (case (car place)
        ((car first) (and (= (length place) 2) (list 0 (second place) 0)))
        ((cdr rest) (and (= (length place) 2) (list 1 (second place) 0)))
        (svref (and (= (length place) 3) (list 2 (second place) (third place))))))))

(defmacro cas (place old new &environment env)
  (let ((atomic (atomic-place place env)))
    (if atomic
        (destructuring-bind (kind object index) atomic
          `(egcl-prim:atomic-operation ,kind ,object ,index ,old ,new))
        (multiple-value-bind (temps values stores writer reader)
            (get-setf-expansion place env)
          (unless (= (length stores) 1)
            (error "CAS requires a single-valued place: ~S" place))
          (let ((expected (gensym)) (actual (gensym)))
            `(let* (,@(mapcar #'list temps values)
                    (,expected ,old)
                    (,(car stores) ,new))
               (egcl-thread:with-mutex (*cas-lock*)
                 (let ((,actual ,reader))
                   (when (eq ,expected ,actual) ,writer)
                   ,actual))))))))

(defun atomic-update-expansion (place delta operator env)
  ;; Retry a compare-exchange until it installs OPERATOR applied to the
  ;; value it read. Return the previous value, as SB-EXT:ATOMIC-INCF.
  (let ((atomic (atomic-place place env)))
    (unless atomic
      (error "Atomic update requires a CAR, CDR or SVREF place: ~S" place))
    (destructuring-bind (kind object index) atomic
      (let ((o (gensym)) (i (gensym)) (d (gensym)) (old (gensym)))
        `(let ((,o ,object) (,i ,index) (,d ,delta))
           (declare (ignorable ,i))
           (loop
             (let ((,old ,(ecase kind
                            (0 `(car ,o))
                            (1 `(cdr ,o))
                            (2 `(svref ,o ,i)))))
               (when (eq ,old (egcl-prim:atomic-operation ,kind ,o ,i ,old (,operator ,old ,d)))
                 (return ,old)))))))))

(defmacro atomic-incf (place &optional (delta 1) &environment env)
  (atomic-update-expansion place delta '+ env))

(defmacro atomic-decf (place &optional (delta 1) &environment env)
  (atomic-update-expansion place delta '- env))

(defun ascii-format-p (format)
  (let ((name (and (symbolp format) (symbol-name format))))
    (cond ((member name '("UTF-8" "UTF8" "DEFAULT") :test #'equal) nil)
          ((member name '("ASCII" "US-ASCII") :test #'equal) t)
          (t (error "Unsupported external format ~S" format)))))

(defun codec-end (source start end)
  (let ((limit (or end (length source))))
    (unless (and (integerp start) (integerp limit) (<= 0 start limit (length source)))
      (error "Invalid text conversion range ~S to ~S" start end))
    limit))

(defun string-to-octets (string &key (external-format :utf-8) (start 0) end null-terminate)
  (check-type string string)
  (let ((ascii (ascii-format-p external-format))
        (limit (codec-end string start end))
        (size (if null-terminate 1 0)))
    (loop for i from start below limit for n = (char-code (char string i)) do
      (incf size (cond ((< n 128) 1)
                       (ascii (error "Cannot encode ~S as ASCII" (char string i)))
                       ((< n 2048) 2) ((< n 65536) 3) (t 4))))
    (let ((out (make-array size :element-type '(unsigned-byte 8))) (at 0))
      (flet ((put (byte) (setf (aref out at) byte) (incf at)))
        (loop for i from start below limit for n = (char-code (char string i)) do
          (cond ((< n 128) (put n))
                ((< n 2048) (put (+ 192 (ash n -6))))
                ((< n 65536) (put (+ 224 (ash n -12))))
                (t (put (+ 240 (ash n -18))) (put (+ 128 (ldb (byte 6 12) n)))))
          (when (>= n 2048) (put (+ 128 (ldb (byte 6 6) n))))
          (when (>= n 128) (put (+ 128 (logand n 63)))))
        (when null-terminate (put 0)))
      out)))

(defun read-octet (vector index)
  (let ((byte (aref vector index)))
    (check-type byte (unsigned-byte 8))
    byte))

(defun octets-to-string (vector &key (external-format :utf-8) (start 0) end)
  (check-type vector vector)
  (let* ((ascii (ascii-format-p external-format))
         (limit (codec-end vector start end))
         (out (make-string (- limit start))) (at 0) (i start))
    ;; Consume the longest valid prefix on malformed input. The first
    ;; offending byte starts the next character, as in Evergreen.
    (loop while (< i limit) do
      (let* ((lead (read-octet vector i))
             (count (cond ((< lead 128) 0) (ascii -1)
                          ((<= 194 lead 223) 1) ((<= 224 lead 239) 2)
                          ((<= 240 lead 244) 3) (t -1)))
             (code (case count (0 lead) (1 (logand lead 31))
                         (2 (logand lead 15)) (3 (logand lead 7)) (t #xfffd))))
        (incf i)
        (dotimes (j count)
          (let ((b (and (< i limit) (read-octet vector i))))
            (unless (and b (<= 128 b 191)
                         (or (plusp j)
                             (case lead (224 (>= b 160)) (237 (< b 160))
                                   (240 (>= b 144)) (244 (< b 144)) (t t))))
              (setq code #xfffd)
              (return))
            (setq code (+ (ash code 6) (- b 128)))
            (incf i)))
        (setf (char out at) (code-char code))
        (incf at)))
    (if (= at (length out)) out (subseq out 0 at))))

(defun packed-octets (sequence)
  (if (typep sequence '(simple-array (unsigned-byte 8) (*)))
      sequence
      (coerce sequence '(simple-array (unsigned-byte 8) (*)))))

(defun inflate (sequence &optional (format :deflate))
  (let* ((name (and (symbolp format) (symbol-name format)))
         (mode (position name '("DEFLATE" "ZLIB" "GZIP") :test #'equal)))
    (unless mode
      (error 'type-error :datum format :expected-type '(member :deflate :zlib :gzip)))
    (or (egcl-prim:inflate (packed-octets sequence) mode)
        (error 'stream-error :stream nil))))

(import '(cas atomic-incf atomic-decf string-to-octets octets-to-string inflate) :egcl-ext)
(export '(cas atomic-incf atomic-decf string-to-octets octets-to-string inflate) :egcl-ext)
;;; Ironclad owns the state vectors. These operations update them in
;;; place and return NIL. The numeric selectors match code/crypto.rs.
(defmacro define-block-operation (name mode &rest args)
  ;; Signal a catchable PROGRAM-ERROR for missing or extra arguments
  ;; even on callers whose fixed-arity ABI check would terminate the call.
  `(defun ,name (&optional ,@(loop for arg in args collect
                                  `(,arg (error 'program-error))) &rest extra)
     (when extra (error 'program-error))
     (unless (egcl-prim:crypto-block ,mode ,@args)
       (error 'simple-type-error :datum :redacted :expected-type nil
              :format-control "Invalid arguments to ~S" :format-arguments (list ',name)))
     nil))

(define-block-operation crypto-aes-encrypt-block 0 keys rounds src start dst offset)
(define-block-operation crypto-aes-decrypt-block 1 keys rounds src start dst offset)
(define-block-operation crypto-ghash-mul 2 accumulator key)
(define-block-operation crypto-sha256-block 3 state data start)
(define-block-operation crypto-sha256-words 4 state words)
(define-block-operation crypto-sha512-block 5 state data start)
(define-block-operation crypto-sha512-words 6 state words)
(define-block-operation crypto-keccak-f1600 7 state)
(define-block-operation crypto-keccak-absorb 8 state rate data start)

(let ((names '(crypto-aes-encrypt-block
               crypto-aes-decrypt-block
               crypto-ghash-mul
               crypto-sha256-block
               crypto-sha256-words
               crypto-sha512-block
               crypto-sha512-words
               crypto-keccak-f1600
               crypto-keccak-absorb)))
  (import names :egcl-ext)
  (export names :egcl-ext))
(in-package :cl-user)

;;; The old Evergreen's DEFTYPE registry, which ports read as
;;; CL::*TYPE-EXPANDERS*. Each
;;; run-time DEFTYPE adds (NAME EXPANDER); see %REGISTER-TYPE-EXPANDER.
(defvar egcl-mop::*type-expanders* nil)

;;; Only the token and callback are strong. The collector updates the token's
;;; association after moving live objects and discards it before address reuse.
(defvar *finalizers* nil)
;; Weak tokens are process-local. Restoring an image must not run stale callbacks.
(push (lambda () (setq *finalizers* nil)) egcl-ext:*init-hooks*)
(defvar *finalizer-lock* (egcl-thread:make-mutex :name "Finalizers" :recursive t))

(defun finalize (object function &key dont-save)
  (declare (ignore dont-save))
  (unless (functionp function)
    (error 'type-error :datum function :expected-type 'function))
  (let ((token (egcl-prim:weak-reference (cons nil nil) object)))
    (unless token (error 'type-error :datum object :expected-type '(or cons array standard-object)))
    (egcl-thread:with-mutex (*finalizer-lock*)
      (push (cons token function) *finalizers*)))
  object)

(defun cancel-finalization (object)
  (egcl-thread:with-mutex (*finalizer-lock*)
    (when object
      (setf *finalizers*
            (delete-if (lambda (entry)
                         (eq object (egcl-prim:weak-reference (car entry))))
                       *finalizers*))))
  nil)

(defun gc (&key full verbose)
  (declare (ignore verbose))
  (egcl-prim:request-gc full)
  ;; Detach first. A callback may register a new finalizer or collect again.
  (let ((pending nil) (live nil))
    (egcl-thread:with-mutex (*finalizer-lock*)
      (dolist (entry *finalizers*)
        (if (egcl-prim:weak-reference (car entry))
            (push entry live)
            (push (cdr entry) pending)))
      (setf *finalizers* (nreverse live)))
    (dolist (callback pending) (ignore-errors (funcall callback))))
  nil)

(import '(gc finalize cancel-finalization) :egcl-ext)
(export '(gc finalize cancel-finalization) :egcl-ext)

(defun get-precise-time ()
  ;; Split one wall-clock sample so the fields cannot straddle a second.
  (multiple-value-bind (seconds fraction) (floor (egcl-prim:clock 7) 1000000000)
    (values (+ seconds 2208988800) fraction)))

(defun real-time-nanoseconds () (egcl-prim:clock 8))

(import '(get-precise-time real-time-nanoseconds) :egcl-ext)
(export '(get-precise-time real-time-nanoseconds) :egcl-ext)

;;; Cryptographically strong bytes from the operating system.
(defun fill-random-bytes (vector &key (start 0) end)
  "Fill VECTOR, an (UNSIGNED-BYTE 8) vector, from START to END with OS random bytes. Return VECTOR."
  (check-type vector (vector (unsigned-byte 8)))
  (let ((end (or end (length vector))))
    (check-type start (integer 0))
    (check-type end (integer 0))
    (unless (<= start end (length vector))
      (error "Bounds ~D and ~D are invalid for a vector of length ~D" start end (length vector)))
    (let ((getrandom (egcl-ffi:foreign-symbol-pointer "getrandom")))
      (if getrandom
          (fill-from-getrandom getrandom vector start end)
          (fill-from-urandom vector start end)))
    vector))

(defun fill-from-getrandom (getrandom vector start end)
  (let* ((count (- end start)) (buffer (egcl-ffi:foreign-alloc (max count 1))) (done 0))
    (unwind-protect
         (progn
           (loop while (< done count) do
             (let ((n (egcl-ffi:foreign-call getrandom :long '(:pointer :size-t :uint)
                                             (list (egcl-ffi:inc-pointer buffer done)
                                                   (- count done) 0))))
               ;; On failure, read the rest from the device instead.
               (if (plusp n) (incf done n) (return))))
           (dotimes (i done)
             (setf (aref vector (+ start i)) (egcl-ffi:mem-ref buffer :uint8 i)))
           (when (< done count) (fill-from-urandom vector (+ start done) end)))
      (egcl-ffi:foreign-free buffer))))

(defun fill-from-urandom (vector start end)
  (with-open-file (in "/dev/urandom" :element-type '(unsigned-byte 8))
    (loop while (< start end) do
      (let ((next (read-sequence vector in :start start :end end)))
        (when (= next start) (error "Could not read OS random bytes from /dev/urandom"))
        (setf start next)))))

(defun os-random-bytes (count)
  "Return a fresh (UNSIGNED-BYTE 8) vector of COUNT OS random bytes."
  (check-type count (integer 0))
  (fill-random-bytes (make-array count :element-type '(unsigned-byte 8))))

(import '(fill-random-bytes os-random-bytes) :egcl-ext)
(export '(fill-random-bytes os-random-bytes) :egcl-ext)
