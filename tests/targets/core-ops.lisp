;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Emit T1 bodies for Core operations that source code does not reach,
;;; with their argument words, for runtime/examples/core_ops.rs.
;;; sbcl --script core-ops.lisp ABI.LISP TARGET-FILE OUTPUT
;;; TARGET-FILE is a port's template file, such as template-s390x.lisp,
;;; or - for x86-64.
(load (second sb-ext:*posix-argv*))
(load "../../compiler/core.lisp")
(load "../../compiler/template.lisp")
(let ((target (third sb-ext:*posix-argv*)))
  (when (search "wasm64" target) (load "../../compiler/wasm.lisp"))
  (when (or (search "arm64" target) (search "ppc64le" target) (search "s390x" target))
    (load "../../compiler/template-risc.lisp"))
  (unless (string= target "-") (load target)))
(in-package #:egcl.abi)

(defun single (x)
  (logior (ash (ldb (byte 32 0) (sb-kernel:single-float-bits x)) 32) +single-tag+))

(defparameter *cases*
  (let ((add '((1 :single-add 2 0 1) (2 :return 2)))
        (mul '((1 :single-mul 2 0 1) (2 :return 2)))
        (fixnum '((1 :fixnum-add 2 0 1 slow) (2 :return 2)
                  (3 :label slow) (4 :constant 2 -1) (5 :return 2))))
    ;; (arity homes operations arguments)
    `((2 3 ,add ,(list (single 1.5) (single 2.25)))
      (2 3 ,add ,(list (single 0.1) (single 0.2)))
      (2 3 ,add ,(list (single -0.0) (single 0.0)))
      (2 3 ,mul ,(list (single 3e38) (single 10.0)))
      (2 3 ,mul ,(list (single 0.0) (single 0.0)))
      (2 3 ,mul ,(list (logior (ash #x7f800000 32) +single-tag+) (single 0.0)))
      (2 3 ,add ,(list (single 1.0) 6))
      (2 3 ,fixnum ,(list 6 8))
      (2 3 ,fixnum ,(list (ash most-positive-fixnum 1) 2))
      (2 3 ,fixnum ,(list 6 (logior (ash 7 32) +single-tag+)))
      ;; Fixnum products, including signs and an overflow.
      ,@(loop for (a b) in '((6 7) (-3 5) (-4 -9) (0 -1) (1073741824 2147483648) (4611686018427387903 2))
              collect `(2 3 ((1 :rational-product 2 0 1) (2 :return 2)) ,(list (* 2 a) (* 2 b))))
      ;; Arithmetic right shifts by tagged counts, with rejected counts.
      ,@(loop for (v n) in '((100 3) (-100 3) (-1 62) (4611686018427387903 62) (5 63) (5 -1))
              collect `(2 3 ((1 :ash-right 2 0 1) (2 :return 2)) ,(list (* 2 v) (ldb (byte 64 0) (* 2 n)))))
      ;; Little-endian halfwords from bytes 12 56 00 9a, including misses.
      ,@(loop for i in '(0 1 2 3 -1)
              collect `(1 6 ((1 :constant 1 4) (2 :constant 2 #x12) (3 :vector-call 3 :octets 1 2)
                             (4 :constant 4 1) (5 :constant 5 #x56)
                             (6 :vector-call 2 :store 3 4 5)
                             (7 :constant 4 2) (8 :constant 5 0) (9 :vector-call 2 :store 3 4 5)
                             (10 :constant 4 3) (11 :constant 5 #x9a) (12 :vector-call 2 :store 3 4 5)
                             (13 :u16le 4 3 0) (14 :return 4))
                          ,(list (ldb (byte 64 0) (* 2 i)))))
      ;; A linked layout and the header of its instance give the same
      ;; fixnum. Test the high bit of the tagged resident ID on every port.
      (0 1 ((1 :structure 0 (:layout-id #x40000007 nil)) (2 :return 0)) ())
      (0 2 ((1 :structure 0 (:allocate #x40000007 nil))
            (2 :structure 1 (:layout-of nil nil) 0) (3 :return 1)) ())
      (1 2 ((1 :structure 1 (:layout-of nil nil) 0) (2 :branch-nil 1 miss)
            (3 :constant 1 -1) (4 :return 1)
            (5 :label miss) (6 :constant 1 1) (7 :return 1)) (42))
      ;; CAR and CDR of a fresh cons by tagged byte offset.
      ,@(loop for offset in '(0 8)
              collect `(0 4 ((1 :constant 0 5) (2 :constant 1 7) (3 :cons 2 0 1)
                             (4 :constant 3 ,offset) (5 :cons-ref 3 2 3) (6 :return 3))
                          ())))))

(with-open-file (out (fourth sb-ext:*posix-argv*) :direction :output
                     :element-type '(unsigned-byte 8) :if-exists :supersede)
  (flet ((word (n) (dotimes (i 8) (write-byte (ldb (byte 8 (* 8 i)) n) out))))
    (word (length *cases*))
    (loop for (arity homes ops args) in *cases* for id from 1 do
      (let ((obj (emit-baseline id 1 arity homes ops)))
        (word (length obj))
        (write-sequence obj out)
        (word (length args))
        (mapc #'word args)))))
