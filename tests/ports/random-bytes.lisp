;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; EGCL-EXT:OS-RANDOM-BYTES, EGCL-EXT:FILL-RANDOM-BYTES and entropy for
;;; (MAKE-RANDOM-STATE T). tests/ports/run.sh expects RANDOM-BYTES-PASS.

(defpackage :random-bytes-test (:use :cl))
(in-package :random-bytes-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form (error () :error))))
     (unless (equalp actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defun octets (n &optional (fill 7))
  (make-array n :element-type '(unsigned-byte 8) :initial-element fill))

(check "length" (length (egcl-ext:os-random-bytes 32)) 32)
(check "type" (typep (egcl-ext:os-random-bytes 5) '(simple-array (unsigned-byte 8) (5))) t)
(check "empty" (egcl-ext:os-random-bytes 0) (octets 0))
(check "large" (length (egcl-ext:os-random-bytes 100000)) 100000)
(check "distinct" (equalp (egcl-ext:os-random-bytes 16) (egcl-ext:os-random-bytes 16)) nil)
(check "returns vector" (let ((v (octets 4))) (eq v (egcl-ext:fill-random-bytes v))) t)
(check "zero-length fill" (egcl-ext:fill-random-bytes (octets 3) :start 1 :end 1) (octets 3))
(check "subrange preserved"
       (let ((v (octets 10)))
         (egcl-ext:fill-random-bytes v :start 2 :end 4)
         (list (subseq v 0 2) (subseq v 4)))
       (list (octets 2) (octets 6)))
(check "subrange filled"
       ;; 64 bytes all equal to 7 after a fill has probability 2^-512.
       (let ((v (octets 70))) (egcl-ext:fill-random-bytes v :start 3 :end 67) (every (lambda (b) (= b 7)) (subseq v 3 67)))
       nil)
(check "adjustable vector"
       (let ((v (make-array 40 :element-type '(unsigned-byte 8) :initial-element 7 :adjustable t)))
         (egcl-ext:fill-random-bytes v :start 4 :end 36)
         (list (subseq v 0 4) (subseq v 36) (every (lambda (b) (= b 7)) (subseq v 4 36))))
       (list (octets 4) (octets 4) nil))
(check "bad end" (egcl-ext:fill-random-bytes (octets 3) :start 2 :end 5) :error)
(check "start past end" (egcl-ext:fill-random-bytes (octets 3) :start 2 :end 1) :error)
(check "string" (egcl-ext:fill-random-bytes "abc") :error)
(check "negative count" (egcl-ext:os-random-bytes -1) :error)
(check "fresh random states differ"
       (let ((a (make-random-state t)) (b (make-random-state t)))
         (equal (loop repeat 4 collect (random most-positive-fixnum a))
                (loop repeat 4 collect (random most-positive-fixnum b))))
       nil)

(if (zerop *failures*)
    (format t "RANDOM-BYTES-PASS~%")
    (format t "RANDOM-BYTES-FAIL ~D~%" *failures*))
