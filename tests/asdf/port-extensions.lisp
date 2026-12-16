;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Adapted from Evergreen c0926876 text_codec_cli and atomic_operations_cli.
(assert (eq :external (nth-value 1 (find-symbol "STRING-TO-OCTETS" :egcl-ext))))
(assert (eq :external (nth-value 1 (find-symbol "OCTETS-TO-STRING" :egcl-ext))))
(let* ((text (coerce (list #\A (code-char #xe9) (code-char #x1f600) #\Z) 'string))
       (bytes (egcl-ext:string-to-octets text)))
  (assert (typep bytes '(simple-array (unsigned-byte 8) (*))))
  (assert (equalp bytes #(65 195 169 240 159 152 128 90)))
  (assert (string= text (egcl-ext:octets-to-string bytes)))
  (assert (equalp #(195 169 240 159 152 128 0)
                 (egcl-ext:string-to-octets text :start 1 :end 3 :null-terminate t)))
  (assert (string= (subseq text 1 3)
                  (egcl-ext:octets-to-string bytes :start 1 :end 7))))
(assert (equalp #(65 0) (egcl-ext:string-to-octets "A" :external-format :ascii :null-terminate t)))
(assert (string= "ABC" (egcl-ext:octets-to-string #(65 66 67) :external-format :ascii)))
(assert (= #xfffd (char-code (char (egcl-ext:octets-to-string #(255)) 0))))
(assert (= #xfffd (char-code (char (egcl-ext:octets-to-string #(255) :external-format :ascii) 0))))
(assert (equalp #() (egcl-ext:string-to-octets "")))
(assert (string= "" (egcl-ext:octets-to-string #())))
(assert (handler-case
            (progn (egcl-ext:string-to-octets (string (code-char #xe9)) :external-format :ascii) nil)
          (error () t)))
(assert (handler-case
            (progn (egcl-ext:octets-to-string #(256)) nil)
          (type-error () t)))
(assert (handler-case
            (progn (egcl-ext:string-to-octets "A" :external-format :unknown) nil)
          (error () t)))
(let* ((base (egcl-ext:string-to-octets "xABCy"))
       (slice (make-array 3 :element-type '(unsigned-byte 8) :displaced-to base :displaced-index-offset 1)))
  (assert (string= "ABC" (egcl-ext:octets-to-string slice))))
(assert (equal '(65533 65 65533)
               (map 'list #'char-code (egcl-ext:octets-to-string #(226 130 65 240 144)))))
(assert (equalp #(0 127 194 128 223 191 224 160 128 244 143 191 191)
                (egcl-ext:string-to-octets
                 (map 'string #'code-char '(0 127 128 2047 2048 1114111)) :external-format :utf8)))

(defparameter *atomic-special* 10)
(defstruct atomic-record (value 20 :type fixnum))
(defclass atomic-object () ((value :initarg :value)))
(let* ((record (make-atomic-record))
       (object (make-instance 'atomic-object :value 30))
       (pair (cons 40 50))
       (vector (vector 60))
       (symbol (make-symbol "ATOMIC-CELLS"))
       (evaluations 0))
  (setf (symbol-value symbol) 70
        (symbol-plist symbol) '(80))
  (assert (= 10 (egcl-ext:cas *atomic-special* 10 11)))
  (assert (= 11 (egcl-ext:cas *atomic-special* 10 12)))
  (assert (= 20 (egcl-ext:cas
                  (atomic-record-value (progn (incf evaluations) record))
                  20 21)))
  (assert (= 30 (egcl-ext:cas
                  (slot-value (progn (incf evaluations) object) 'value)
                  30 31)))
  (assert (= 40 (egcl-ext:cas
                  (car (progn (incf evaluations) pair)) 40 41)))
  (assert (= 50 (egcl-ext:cas
                  (cdr (progn (incf evaluations) pair)) 50 51)))
  (assert (= 60 (egcl-ext:cas
                  (svref (progn (incf evaluations) vector) 0) 60 61)))
  (assert (= 70 (egcl-ext:cas
                  (symbol-value (progn (incf evaluations) symbol)) 70 71)))
  (assert (equal '(80)
                 (egcl-ext:cas
                   (symbol-plist (progn (incf evaluations) symbol))
                   (symbol-plist symbol) '(81))))
  (assert (= 7 evaluations))
  (assert (= 11 *atomic-special*))
  (assert (= 21 (atomic-record-value record)))
  (assert (= 31 (slot-value object 'value)))
  (assert (equal '(41 . 51) pair))
  (assert (= 61 (svref vector 0)))
  (assert (= 71 (symbol-value symbol)))
  (assert (equal '(81) (symbol-plist symbol))))
(assert (find-package :egcl-ext))

(defparameter *cas-cell* (list 0))
(defun increment-with-cas ()
  (dotimes (i 500)
    (loop for old = (car *cas-cell*)
          until (eql old (egcl-ext:cas (car *cas-cell*) old (1+ old))))))
(let ((threads (loop repeat 3 collect (egcl-thread:make-thread #'increment-with-cas))))
  (mapc #'egcl-thread:join-thread threads))
(assert (= 1500 (car *cas-cell*)))

(let ((before (get-universal-time))
      (start (egcl-ext:real-time-nanoseconds)))
  (multiple-value-bind (seconds nanos) (egcl-ext:get-precise-time)
    (assert (<= before seconds (get-universal-time)))
    (assert (<= 0 nanos 999999999)))
  (assert (<= start (egcl-ext:real-time-nanoseconds))))
