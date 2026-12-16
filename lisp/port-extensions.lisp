;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :egcl-ports (:use :cl))
(in-package :egcl-ports)

;;; Serialize compare-and-swap operations across native threads. Keep
;;; user argument evaluation outside the lock. The normal SETF writer
;;; supplies any generational and concurrent collector barriers.
(defvar *cas-lock* (egcl-thread:make-mutex :name "CAS" :recursive t))

(defmacro cas (place old new &environment env)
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
             ,actual))))))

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

(import '(cas string-to-octets octets-to-string inflate) :egcl-ext)
(export '(cas string-to-octets octets-to-string inflate) :egcl-ext)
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
