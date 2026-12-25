;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; One-call binary exchanges with a foreign bridge. A request is packed into
;;; a nonmoving octet buffer, borrowed once and handed to one foreign call,
;;; which writes its reply into the same buffer. Values use the host's byte
;;; order. An item is (TAG . PAYLOAD), where TAG is a character and PAYLOAD is
;;;   NIL                     for tags without a payload
;;;   an integer              for i64 tags
;;;   a float                 for f64 tags
;;;   a string or octets      for byte tags, sent as u32 length and bytes
;;;   (FIRST . SECOND)        for nested tags: two items, one after the other
;;; TAG-CLASS fixes each tag's payload; each bridge decides which tags it accepts.
(defpackage :egcl-wire
  (:use :cl)
  (:export :exchange :read-field :read-text :bridge-failure))
(in-package :egcl-wire)

(define-condition bridge-failure (error)
  ((message :initarg :message :reader bridge-failure-message))
  (:report (lambda (c s) (write-string (bridge-failure-message c) s))))
(defun %fail (control &rest args)
  (error 'bridge-failure :message (apply #'format nil control args)))

(defun tag-class (tag)
  (case tag
    ((#\I #\C #\H) :i64)
    ((#\D #\F) :f64)
    ((#\Y #\K) :nested)
    ((#\N #\T #\Z #\V) :none)
    (t :bytes)))

(defvar *little-endian*
  (let ((v (egcl-ffi:make-shareable-byte-vector 4)))
    (egcl-ffi:with-pointer-to-vector-data (p v) (setf (egcl-ffi:mem-ref p :uint32) 1))
    (= 1 (aref v 0))))

;;; Move 64-bit values as two 32-bit halves so ordinary values stay fixnums.
(defun put-u32 (buffer at value)
  (if *little-endian*
      (setf (aref buffer at) (ldb (byte 8 0) value) (aref buffer (+ at 1)) (ldb (byte 8 8) value)
            (aref buffer (+ at 2)) (ldb (byte 8 16) value) (aref buffer (+ at 3)) (ldb (byte 8 24) value))
      (setf (aref buffer (+ at 3)) (ldb (byte 8 0) value) (aref buffer (+ at 2)) (ldb (byte 8 8) value)
            (aref buffer (+ at 1)) (ldb (byte 8 16) value) (aref buffer at) (ldb (byte 8 24) value)))
  (+ at 4))
(defun get-u32 (buffer at)
  (if *little-endian*
      (logior (aref buffer at) (ash (aref buffer (+ at 1)) 8)
              (ash (aref buffer (+ at 2)) 16) (ash (aref buffer (+ at 3)) 24))
      (logior (aref buffer (+ at 3)) (ash (aref buffer (+ at 2)) 8)
              (ash (aref buffer (+ at 1)) 16) (ash (aref buffer at) 24))))
(defun put-i64 (buffer at value)
  (let ((low (ldb (byte 32 0) value)) (high (ldb (byte 32 32) value)))
    (if *little-endian*
        (put-u32 buffer (put-u32 buffer at low) high)
        (put-u32 buffer (put-u32 buffer at high) low))))
(defun get-i64 (buffer at)
  (let* ((first (get-u32 buffer at)) (second (get-u32 buffer (+ at 4)))
         (low (if *little-endian* first second)) (high (if *little-endian* second first)))
    (+ (ash (if (logbitp 31 high) (- high (ash 1 32)) high) 32) low)))

;;; Strings are written as UTF-8 straight into the buffer, without a copy.
(defun utf-8-size (string)
  (loop for c across string
        sum (let ((n (char-code c))) (cond ((< n #x80) 1) ((< n #x800) 2) ((< n #x10000) 3) (t 4)))))
(defun put-utf-8 (buffer at string)
  (flet ((put (byte) (setf (aref buffer at) byte) (incf at)))
    (loop for c across string for n = (char-code c) do
      (cond ((< n #x80) (put n))
            ((< n #x800) (put (logior #xc0 (ash n -6))) (put (logior #x80 (logand n #x3f))))
            ((< n #x10000) (put (logior #xe0 (ash n -12))) (put (logior #x80 (ldb (byte 6 6) n)))
             (put (logior #x80 (logand n #x3f))))
            (t (put (logior #xf0 (ash n -18))) (put (logior #x80 (ldb (byte 6 12) n)))
               (put (logior #x80 (ldb (byte 6 6) n))) (put (logior #x80 (logand n #x3f)))))))
  at)
(defun item-size (item)
  (destructuring-bind (tag . payload) item
    (case (tag-class tag)
      (:nested (+ 1 (item-size (car payload)) (item-size (cdr payload))))
      ((:i64 :f64) 9)
      (:none 1)
      (t (+ 5 (if (stringp payload) (utf-8-size payload) (length payload)))))))

(defun pack (buffer at item doubles)
  "Write ITEM at AT, returning the next offset and the pending doubles."
  (destructuring-bind (tag . payload) item
    (setf (aref buffer at) (char-code tag))
    (incf at)
    (case (tag-class tag)
      (:nested
       (multiple-value-setq (at doubles) (pack buffer at (car payload) doubles))
       (pack buffer at (cdr payload) doubles))
      (:i64
       (unless (typep payload '(signed-byte 64)) (%fail "Integer ~S does not fit 64 bits" payload))
       (values (put-i64 buffer at payload) doubles))
      (:f64
       ;; Floats need the FFI to reach their bits; write them once borrowed.
       (values (+ at 8) (acons at (coerce payload 'double-float) doubles)))
      (:none (values at doubles))
      (t
       (if (stringp payload)
           (let ((end (put-utf-8 buffer (+ at 4) payload)))
             (put-u32 buffer at (- end at 4))
             (values end doubles))
           (progn
             (put-u32 buffer at (length payload))
             (replace buffer payload :start1 (+ at 4))
             (values (+ at 4 (length payload)) doubles)))))))

;;; Readers decode a reply while its buffer is still borrowed.
(defstruct (reader (:constructor make-reader (buffer pointer at end))) buffer pointer at end)
(defun need (reader n)
  (when (> (+ (reader-at reader) n) (reader-end reader)) (%fail "Truncated bridge reply")))
(defun read-u32 (reader)
  (need reader 4)
  (prog1 (get-u32 (reader-buffer reader) (reader-at reader)) (incf (reader-at reader) 4)))
(defun read-octets (reader)
  "Read a u32 length and that many bytes as a fresh octet vector."
  (let* ((n (read-u32 reader)) (at (reader-at reader)))
    (need reader n)
    (incf (reader-at reader) n)
    (subseq (reader-buffer reader) at (+ at n))))
(defun read-text (reader)
  "Read a u32 length and that many UTF-8 bytes as a string."
  (let* ((n (read-u32 reader)) (at (reader-at reader)))
    (need reader n)
    (incf (reader-at reader) n)
    (if (zerop n) "" (egcl-ext:octets-to-string (reader-buffer reader) :start at :end (+ at n)))))
(defun read-field (reader)
  "Return the next field's tag and payload. Byte payloads are octet vectors."
  (need reader 1)
  (let ((tag (code-char (aref (reader-buffer reader) (reader-at reader)))))
    (incf (reader-at reader))
    (case (tag-class tag)
      (:i64
           (need reader 8)
           (let ((n (get-i64 (reader-buffer reader) (reader-at reader))))
             (incf (reader-at reader) 8)
             (values tag n)))
      (:f64
           (need reader 8)
           (let ((x (egcl-ffi:mem-ref (reader-pointer reader) :double (reader-at reader))))
             (incf (reader-at reader) 8)
             (values tag (if (char= tag #\F) (coerce x 'single-float) x))))
      (:none (values tag nil))
      (t (values tag (read-octets reader))))))

;;; Reuse request buffers. Each is nonmoving, so borrowing never copies.
(defconstant +buffer-size+ 4096)
(defvar *pool* nil)
(defvar *pool-lock* (egcl-thread:make-mutex :name "bridge buffers"))
(defun acquire (size)
  (if (> size +buffer-size+)
      (egcl-ffi:make-shareable-byte-vector size)
      (or (egcl-thread:with-mutex (*pool-lock*) (pop *pool*))
          (egcl-ffi:make-shareable-byte-vector +buffer-size+))))
(defun recycle (buffer)
  (when (= (length buffer) +buffer-size+)
    (egcl-thread:with-mutex (*pool-lock*) (push buffer *pool*))))

(defun exchange (send take operation items decode)
  "Send OPERATION and ITEMS through one foreign call and DECODE the reply.
The buffer starts with its capacity as a u32, followed by the request, so
SEND and TAKE receive only a pointer: each foreign argument costs about a
microsecond. SEND returns the reply length, or minus the length of a reply
that did not fit, which TAKE then copies into a larger buffer. Either may
return the reply's offset as a second value; it defaults to 0. DECODE
receives a reader that is valid only during the call. Only EXCHANGE may call
SEND: the guest trusts the capacity header, and each reply overwrites it."
  (let* ((size (reduce #'+ items :key #'item-size :initial-value 9))
         (buffer (acquire size))
         (at (put-u32 buffer (progn (put-u32 buffer 0 (length buffer))
                                    (setf (aref buffer 4) operation)
                                    5)
                      (length items)))
         (doubles nil))
    (dolist (item items) (multiple-value-setq (at doubles) (pack buffer at item doubles)))
    (unwind-protect
         (let ((reply
                 (egcl-ffi:with-pointer-to-vector-data (pointer buffer)
                   (loop for (offset . x) in doubles do (setf (egcl-ffi:mem-ref pointer :double offset) x))
                   (multiple-value-bind (n start) (funcall send pointer)
                     (cond ((plusp n) (return-from exchange
                                        (funcall decode (make-reader buffer pointer (or start 0)
                                                                     (+ (or start 0) n)))))
                           ((zerop n) (%fail "Bridge reply allocation failed"))
                           (t (- n)))))))
           (let ((large (egcl-ffi:make-shareable-byte-vector (max reply 4))))
             (put-u32 large 0 (length large))
             (egcl-ffi:with-pointer-to-vector-data (pointer large)
               (multiple-value-bind (n start) (funcall take pointer)
                 (unless (plusp n) (%fail "Bridge reply was lost"))
                 (funcall decode (make-reader large pointer (or start 0) (+ (or start 0) n)))))))
      (recycle buffer))))
