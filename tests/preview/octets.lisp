;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defstruct buffer
  (bytes (make-array 17 :element-type '(unsigned-byte 8) :initial-element 255)
         :type (vector (unsigned-byte 8))))

(defun main ()
  (let* ((first (make-buffer))
         (second (make-buffer))
         (bytes (buffer-bytes first)))
    (values (array-total-size bytes) (length bytes) (simple-vector-p bytes)
            (typep bytes '(vector (unsigned-byte 8)))
            (typep "x" '(vector (unsigned-byte 8)))
            (aref bytes 0) (setf (aref bytes 16) 128)
            (setf (aref bytes 7) 0) (aref bytes 7)
            (aref bytes 8) (aref bytes 16) (aref (buffer-bytes second) 16)
            (aref (make-array 1 :element-type '(unsigned-byte 8)) 0))))
(defun bad-value (x)
  (setf (aref (buffer-bytes (make-buffer)) 0) x))
(defun bad-index (x)
  (aref (buffer-bytes (make-buffer)) x))
(defun bad-reader () (buffer-bytes nil))
(defun bad-field () (setf (buffer-bytes (make-buffer)) (vector 1)))
(defun bad-init () (make-array 1 :element-type '(unsigned-byte 8) :initial-element nil))
(defun bad-svref () (setf (svref (buffer-bytes (make-buffer)) 0) 1))

(defun pressure ()
  (let ((b (make-array 65537 :element-type '(unsigned-byte 8))))
    (setf (aref b 0) 17)
    (setf (aref b 65536) 254)
    (make-array 65537 :element-type '(unsigned-byte 8))
    (make-array 65537 :element-type '(unsigned-byte 8))
    (values (aref b 0) (aref b 65536) (length b))))
