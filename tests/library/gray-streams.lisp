;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defpackage :gtest (:use :cl #+sbcl :sb-gray #+egcl :egcl-gray-streams)) t)
(progn (setf *package* (find-package :gtest)) t)
(progn (defclass upcase-out (fundamental-character-output-stream) ((target :initarg :target) (col :initform 0))) t)
(progn (defmethod stream-write-char ((s upcase-out) ch) (write-char (char-upcase ch) (slot-value s 'target)) (setf (slot-value s 'col) (if (eql ch #\Newline) 0 (1+ (slot-value s 'col)))) ch) t)
(progn (defmethod stream-line-column ((s upcase-out)) (slot-value s 'col)) t)
(progn (defclass str-in (fundamental-character-input-stream) ((text :initarg :text) (pos :initform 0))) t)
(progn (defmethod stream-read-char ((s str-in)) (with-slots (text pos) s (if (< pos (length text)) (prog1 (char text pos) (incf pos)) :eof))) t)
(progn (defmethod stream-unread-char ((s str-in) ch) (declare (ignore ch)) (decf (slot-value s 'pos)) nil) t)
(let* ((sink (make-string-output-stream)) (s (make-instance 'upcase-out :target sink))) (format s "hello ~a~%" 42) (write-string "abc" s) (fresh-line s) (fresh-line s) (write-char #\z s) (terpri s) (print 'sym s) (list (get-output-stream-string sink) (streamp s) (output-stream-p s) (input-stream-p s) (open-stream-p s) (stream-element-type s) (typep s 'stream)))
(let ((s (make-instance 'str-in :text (format nil "ab cd~%(1 2 x) rest")))) (list (read-char s) (peek-char nil s) (peek-char t (progn (read-char s) s)) (read-line s) (read-preserving-whitespace s) (read-line s nil :eof) (read-char s nil :done) (close s) (open-stream-p s)))
(let ((s (make-instance 'str-in :text "xy"))) (list (listen s) (read-char-no-hang s) (unread-char #\x s) (read-char s) (input-stream-p s)))
(progn (defclass octets-out (fundamental-binary-output-stream) ((bytes :initform nil))) t)
(progn (defmethod stream-write-byte ((s octets-out) b) (push b (slot-value s 'bytes)) b) t)
(let ((s (make-instance 'octets-out))) (write-byte 7 s) (write-byte 8 s) (reverse (slot-value s 'bytes)))
(progn (defclass octets-in (fundamental-binary-input-stream) ((bytes :initarg :bytes))) t)
(progn (defmethod stream-read-byte ((s octets-in)) (if (slot-value s 'bytes) (pop (slot-value s 'bytes)) :eof)) t)
(let ((s (make-instance 'octets-in :bytes (list 9 8)))) (list (read-byte s) (read-byte s) (read-byte s nil :eof)))
(let* ((sink (make-string-output-stream)) (s (make-instance 'upcase-out :target sink)) (b (make-broadcast-stream s))) (format b "x~a" 1) (finish-output s) (force-output s) (clear-output s) (get-output-stream-string sink))
(let* ((sink (make-string-output-stream)) (*standard-output* (make-instance 'upcase-out :target sink))) (princ "via standard output") (terpri) (get-output-stream-string sink))
;; A built-in stream must bypass the user-installed Gray dispatcher.
(let* ((s (make-string-input-stream "xy")) (calls 0) #+egcl (egcl-ext:*gray-stream-dispatch* (lambda (op stream) (declare (ignore op)) (when (eq stream s) (incf calls)) nil))) #+egcl (declare (special egcl-ext:*gray-stream-dispatch*)) (let ((*standard-input* s)) (list (peek-char nil s) (read-char s) (read-line) calls)))
