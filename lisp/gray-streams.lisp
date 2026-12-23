;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Gray streams, adapted from Evergreen c0926876 lib/boot.lisp. User
;;; classes extend FUNDAMENTAL-STREAM and specialize the STREAM-*
;;; generics. Native streams stay in the library: each standard stream
;;; function tries them first and otherwise calls the dispatcher below,
;;; installed in EGCL-EXT:*GRAY-STREAM-DISPATCH*. trivial-gray-streams
;;; imports the protocol from EGCL-GRAY-STREAMS.
(defpackage :egcl-gray-streams
  (:use :common-lisp)
  (:export #:fundamental-stream #:fundamental-input-stream #:fundamental-output-stream
           #:fundamental-character-stream #:fundamental-binary-stream
           #:fundamental-character-input-stream #:fundamental-character-output-stream
           #:fundamental-binary-input-stream #:fundamental-binary-output-stream
           #:stream-read-char #:stream-unread-char #:stream-read-char-no-hang
           #:stream-peek-char #:stream-listen #:stream-read-line #:stream-clear-input
           #:stream-write-char #:stream-line-column #:stream-start-line-p
           #:stream-write-string #:stream-terpri #:stream-fresh-line
           #:stream-finish-output #:stream-force-output #:stream-clear-output
           #:stream-advance-to-column #:stream-read-byte #:stream-write-byte
           #:stream-read-sequence #:stream-write-sequence #:stream-file-position))

(in-package :egcl-gray-streams)

;;; Base classes. FUNDAMENTAL-STREAM is a STREAM, so methods specialized
;;; on STREAM apply to Gray streams too.
(defclass fundamental-stream (standard-object stream)
  ((open-p :initform t)))
(defclass fundamental-input-stream (fundamental-stream) ())
(defclass fundamental-output-stream (fundamental-stream) ())
(defclass fundamental-character-stream (fundamental-stream) ())
(defclass fundamental-binary-stream (fundamental-stream) ())
(defclass fundamental-character-input-stream
    (fundamental-input-stream fundamental-character-stream) ())
(defclass fundamental-character-output-stream
    (fundamental-output-stream fundamental-character-stream) ())
(defclass fundamental-binary-input-stream
    (fundamental-input-stream fundamental-binary-stream) ())
(defclass fundamental-binary-output-stream
    (fundamental-output-stream fundamental-binary-stream) ())

;;; The protocol. Input generics return :EOF at end of file.
(defgeneric stream-read-char (stream))
(defgeneric stream-unread-char (stream character))
(defgeneric stream-read-char-no-hang (stream))
(defgeneric stream-peek-char (stream))
(defgeneric stream-listen (stream))
(defgeneric stream-read-line (stream))
(defgeneric stream-clear-input (stream))
(defgeneric stream-read-byte (stream))
(defgeneric stream-read-sequence (stream sequence start end))
;; As SBCL's SB-GRAY:STREAM-FILE-POSITION: with no POSITION-SPEC return
;; the position or NIL; with one, move there and return true on success.
(defgeneric stream-file-position (stream &optional position-spec))

(defgeneric stream-write-char (stream character))
(defgeneric stream-line-column (stream))
(defgeneric stream-start-line-p (stream))
(defgeneric stream-write-string (stream string &optional start end))
(defgeneric stream-terpri (stream))
(defgeneric stream-fresh-line (stream))
(defgeneric stream-finish-output (stream))
(defgeneric stream-force-output (stream))
(defgeneric stream-clear-output (stream))
(defgeneric stream-advance-to-column (stream column))
(defgeneric stream-write-byte (stream integer))
(defgeneric stream-write-sequence (stream sequence start end))

(defgeneric gray-stream-element-type (stream))

;;; Required operations report the missing method by class.
(defmethod stream-read-char ((stream fundamental-input-stream))
  (error "STREAM-READ-CHAR is not implemented for ~S" (type-of stream)))
(defmethod stream-write-char ((stream fundamental-output-stream) character)
  (declare (ignore character))
  (error "STREAM-WRITE-CHAR is not implemented for ~S" (type-of stream)))
(defmethod stream-unread-char ((stream fundamental-input-stream) character)
  (declare (ignore character))
  (error "STREAM-UNREAD-CHAR is not implemented for ~S" (type-of stream)))
(defmethod stream-read-byte ((stream fundamental-input-stream))
  (error "STREAM-READ-BYTE is not implemented for ~S" (type-of stream)))
(defmethod stream-write-byte ((stream fundamental-output-stream) integer)
  (declare (ignore integer))
  (error "STREAM-WRITE-BYTE is not implemented for ~S" (type-of stream)))

;;; Input defaults.
(defmethod stream-peek-char ((stream fundamental-character-input-stream))
  (let ((c (stream-read-char stream)))
    (unless (eq c :eof) (stream-unread-char stream c))
    c))

(defmethod stream-read-char-no-hang ((stream fundamental-character-input-stream))
  (stream-read-char stream))

(defmethod stream-listen ((stream fundamental-character-input-stream))
  (let ((c (stream-read-char-no-hang stream)))
    (cond ((or (eq c :eof) (null c)) nil)
          (t (stream-unread-char stream c) t))))

(defmethod stream-clear-input ((stream fundamental-input-stream)) nil)

(defmethod stream-read-line ((stream fundamental-character-input-stream))
  (let ((out (make-string-output-stream)))
    (loop
      (let ((c (stream-read-char stream)))
        (cond ((eq c :eof) (return (values (get-output-stream-string out) t)))
              ((eql c #\Newline) (return (values (get-output-stream-string out) nil)))
              (t (write-char c out)))))))

(defmethod stream-read-sequence ((stream fundamental-input-stream) sequence start end)
  (let ((characters (typep stream 'fundamental-character-stream)))
    (do ((index start (1+ index)))
        ((>= index end) index)
      (let ((element (if characters (stream-read-char stream) (stream-read-byte stream))))
        (when (eq element :eof) (return index))
        (setf (elt sequence index) element)))))

;; A stream that does not track its position reports it as unknown.
(defmethod stream-file-position ((stream fundamental-stream) &optional position-spec)
  (declare (ignore position-spec))
  nil)

;;; Output defaults.
(defmethod stream-line-column ((stream fundamental-character-output-stream)) nil)

(defmethod stream-start-line-p ((stream fundamental-character-output-stream))
  (eql (stream-line-column stream) 0))

(defmethod stream-write-string ((stream fundamental-character-output-stream) string
                                &optional (start 0) end)
  (let ((end (or end (length string))))
    (do ((i start (1+ i)))
        ((>= i end) string)
      (stream-write-char stream (char string i)))))

(defmethod stream-terpri ((stream fundamental-character-output-stream))
  (stream-write-char stream #\Newline)
  nil)

(defmethod stream-fresh-line ((stream fundamental-character-output-stream))
  (unless (stream-start-line-p stream)
    (stream-terpri stream)
    t))

(defmethod stream-advance-to-column ((stream fundamental-character-output-stream) column)
  (let ((current (stream-line-column stream)))
    (when current
      (dotimes (i (- column current)) (stream-write-char stream #\Space))
      t)))

;; A string goes through STREAM-WRITE-STRING, so a stream that
;; specializes it sees one call. Other elements are written one at a
;; time, characters with STREAM-WRITE-CHAR and integers with
;; STREAM-WRITE-BYTE.
(defmethod stream-write-sequence ((stream fundamental-output-stream) sequence start end)
  (let ((end (or end (length sequence))))
    (if (stringp sequence)
        (stream-write-string stream sequence start end)
        (do ((index start (1+ index)))
            ((>= index end))
          (let ((element (elt sequence index)))
            (if (characterp element)
                (stream-write-char stream element)
                (stream-write-byte stream element)))))
    sequence))

(defmethod stream-finish-output ((stream fundamental-output-stream)) nil)
(defmethod stream-force-output ((stream fundamental-output-stream)) nil)
(defmethod stream-clear-output ((stream fundamental-output-stream)) nil)

(defmethod gray-stream-element-type ((stream fundamental-character-stream)) 'character)
(defmethod gray-stream-element-type ((stream fundamental-binary-stream)) '(unsigned-byte 8))
(defmethod gray-stream-element-type ((stream fundamental-stream)) t)

;;; CLOSE, OPEN-STREAM-P, INPUT-STREAM-P, OUTPUT-STREAM-P and
;;; STREAM-ELEMENT-TYPE become generic once a method names them, as
;;; libraries such as flexi-streams do for their own classes. Compiled
;;; calls still reach the native functions, which hand Gray streams to
;;; the dispatcher, which calls these generics. EVAL installs the
;;; defaults as the REPL would, leaving the native entries in place. A
;;; saved image cannot keep code compiled while it is built, so they are
;;; installed at start-up, before a library adds its own methods. That
;;; session sees the classes but not their generated accessors.
(defvar *standard-methods* nil)
(defvar *standard-methods-lock* (egcl-thread:make-mutex :name "Gray stream methods" :recursive t))

;;; Install once even when several threads arrive together. T is the
;;; lock-free fast path. Defining the methods can re-enter through the
;;; dispatcher on the installing thread, which then sees :INSTALLING.
;;; Other threads wait on the lock until the methods exist.
(defun ensure-standard-methods ()
  (unless (eq *standard-methods* t)
    (egcl-thread:with-mutex (*standard-methods-lock*)
      (unless *standard-methods*
        (setf *standard-methods* :installing)
        (install-standard-methods)
        (setf *standard-methods* t)))))

(defun install-standard-methods ()
    (eval '(progn
            (defmethod close ((stream fundamental-stream) &key abort)
              (declare (ignore abort))
              (setf (slot-value stream 'open-p) nil)
              t)
            (defmethod open-stream-p ((stream fundamental-stream))
              (slot-value stream 'open-p))
            (defmethod input-stream-p ((stream fundamental-stream))
              (typep stream 'fundamental-input-stream))
            (defmethod output-stream-p ((stream fundamental-stream))
              (typep stream 'fundamental-output-stream))
            (defmethod stream-element-type ((stream fundamental-stream))
              (gray-stream-element-type stream))
            ;; Other streams keep the native functions, which these
            ;; direct calls reach.
            (defmethod close ((stream t) &key abort) (close stream :abort abort))
            (defmethod open-stream-p ((stream t)) (open-stream-p stream))
            (defmethod input-stream-p ((stream t)) (input-stream-p stream))
            (defmethod output-stream-p ((stream t)) (output-stream-p stream))
            (defmethod stream-element-type ((stream t)) (stream-element-type stream)))))

(defun gray-dispatch (operation stream &rest args)
  (unless (eq operation :streamp) (ensure-standard-methods))
  (case operation
    (:streamp (typep stream 'fundamental-stream))
    (:open-stream-p (funcall 'open-stream-p stream))
    (:input-stream-p (funcall 'input-stream-p stream))
    (:output-stream-p (funcall 'output-stream-p stream))
    (:element-type (funcall 'stream-element-type stream))
    (:close (funcall 'close stream))
    (:read-char (stream-read-char stream))
    (:peek-char (stream-peek-char stream))
    (:unread-char (stream-unread-char stream (first args)))
    (:read-char-no-hang (stream-read-char-no-hang stream))
    (:read-line (stream-read-line stream))
    (:listen (stream-listen stream))
    (:clear-input (stream-clear-input stream))
    (:read-byte (stream-read-byte stream))
    (:read-sequence (stream-read-sequence stream (first args) (second args) (third args)))
    (:write-char (stream-write-char stream (first args)))
    (:write-string (apply #'stream-write-string stream args))
    (:advance-to-column (stream-advance-to-column stream (first args)))
    (:write-sequence (stream-write-sequence stream (first args) (second args) (third args)))
    (:write-byte (stream-write-byte stream (first args)))
    (:start-line-p (stream-start-line-p stream))
    (:line-column (stream-line-column stream))
    (:fresh-line (stream-fresh-line stream))
    (:finish-output (stream-finish-output stream))
    (:force-output (stream-force-output stream))
    (:clear-output (stream-clear-output stream))
    (:file-position (if args
                        (stream-file-position stream (first args))
                        (stream-file-position stream)))
    (t (error "Unknown Gray stream operation ~S" operation))))

(declaim (special egcl-ext:*gray-stream-dispatch*))
(setf egcl-ext:*gray-stream-dispatch* #'gray-dispatch)
(push #'ensure-standard-methods egcl-ext:*init-hooks*)

(in-package :cl-user)
