;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Drakma passes the element type as an argument when reading a chunked
;;; response. Flexi-streams uses the buffer's storage type to select byte I/O.
(deftype packet-byte (width) `(unsigned-byte ,width))
(deftype packet-octet () '(packet-byte 8))
(defun packet-buffer (type)
  (let ((buffer (make-array 8 :element-type type))
        (result (make-array 8 :element-type type :adjustable t)))
    (replace buffer #(0 128 255))
    (replace result buffer :end2 3)
    (adjust-array result 3)
    (list (upgraded-array-element-type type) (array-element-type buffer)
          (array-element-type result) (coerce result 'list))))
(packet-buffer 'packet-octet)
(packet-buffer '(packet-byte 16))
(defun packet-view (type data)
  (make-array 2 :element-type type :displaced-to data :displaced-index-offset 1))
(let ((data (make-array 3 :element-type '(unsigned-byte 8) :initial-contents '(1 2 3))))
  (coerce (packet-view 'packet-octet data) 'list))
(defun packet-table (type) (make-array '(2 3) :element-type type))
(array-element-type (packet-table 'packet-octet))
(defun packet-typep (v type) (typep v (list 'vector type)))
(packet-typep (make-array 3 :element-type '(unsigned-byte 8)) 'packet-octet)
(deftype packet-char () 'character)
(subtypep '(vector packet-char) 'string)
