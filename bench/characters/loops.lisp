;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(in-package :cl-user)

(declaim (notinline fetch-character count-character))
(defun fetch-character (s i) (char s i))
(defun count-character (c) (char-code c))
(defvar *input-text* nil)
(defvar *on-character* #'count-character)

(defmacro define-scan (name expression)
  `(defun ,name (s)
     (let ((total 0))
       (dotimes (i (length s) total)
         (incf total (char-code ,expression))))))

(define-scan scan-direct (char s i))
(define-scan scan-call (fetch-character s i))
(define-scan scan-special (char *input-text* i))
(define-scan scan-bind (let ((*input-text* s)) (char *input-text* i)))

(defun scan-outer (s)
  (let ((*input-text* s)) (scan-special s)))

(defmacro define-reader (name expression)
  `(defun ,name (s)
     (let ((in (make-string-input-stream s)) (total 0))
       (dotimes (i (length s))
         (incf total ,expression))
       (unless (and (= (file-position in) (length s)) (null (read-char in nil)))
         (error "Incorrect stream position"))
       total)))

(define-reader scan-read (char-code (read-char in)))
(define-reader scan-peek (progn (peek-char nil in) (char-code (read-char in))))
(define-reader scan-skip (progn (peek-char t in) (char-code (read-char in))))
(define-reader scan-handler (count-character (read-char in)))
(define-reader scan-funcall (funcall *on-character* (read-char in)))

(defun run-scans (fn s calls checksum)
  (let ((total 0))
    (dotimes (i calls) (incf total (funcall fn s)))
    (unless (= total (* calls checksum)) (error "Incorrect checksum"))
    total))

(defun measure-scans (size calls samples)
  (let* ((s (make-string size))
         (*input-text* s)
         (checksum 0))
    (dotimes (i size)
      (let ((c (char "aλ水Z" (mod i 4))))
        (setf (char s i) c)
        (incf checksum (char-code c))))
    (dolist (name '(scan-direct scan-call scan-special scan-outer scan-bind
                    scan-read scan-peek scan-skip scan-handler scan-funcall))
      (let ((fn (symbol-function name)))
        (run-scans fn s calls checksum)
        (dotimes (k samples)
          (let* ((start (get-internal-real-time))
                 (result (run-scans fn s calls checksum))
                 (elapsed (- (get-internal-real-time) start)))
            (format t "~&SCAN ~A ~D ~D ~D ~D ~D~%"
                    name size calls result elapsed internal-time-units-per-second)))))))
