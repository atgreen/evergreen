;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/places" "bootstrap/cltl2"
                "front" "regalloc" "facts" "cfg" "pruned" "loops"
                "ranges" "select" "live" "assign" "assigned" "rewrites" "inline" "profiles" "osr" "template-risc" "a64" "assigned-arm64"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)
(load "../profile-path.lisp")

(load "../../lisp/disasm-a64.lisp")
(setf *a64-listing* (not (member "--arm-direct" sb-ext:*posix-argv* :test #'string=)))

;; Production emission needs neither an assembly listing nor a decoder.
(let* ((*a64-listing* nil)
       (core (make-core-function :arity 1 :homes 1 :operations '((1 :return 0))))
       (unit (arm64-t1-assembly core 1 1)))
  (assert (null (a64-unit-listing unit)))
  (assert (equalp #(253 123 191 169) (subseq (a64-unit-text unit) 0 4))))
(assert (equal (egcl-disasm:decode-a64 #xffffffff) ".inst 0xFFFFFFFF"))
(assert (equal (egcl-disasm:decode-a64 #x79401000) "ldrh w0, [x0, #8]"))
(assert (equal (multiple-value-list (egcl-disasm:decode-a64 #x17ffffff 8))
               '("b .-4" 4 t)))
(assert (handler-case (progn (a64-s 8192 14 5) nil) (error () t)))
(assert (handler-case (progn (a64-mask 0) nil) (error () t)))

;; Every nonempty proper run in a repeated power-of-two element.
(loop for size in '(2 4 8 16 32 64)
      for copies = (/ #xffffffffffffffff (1- (ash 1 size))) do
  (loop for ones from 1 below size for run = (1- (ash 1 ones)) do
    (dotimes (rotation size)
      (let* ((bits (logior (ash run rotation) (ash run (- rotation size))))
             (mask (* copies (ldb (byte size 0) bits))))
        (assert (= mask (egcl-disasm::a64-logical (a64-mask mask))))))))

(defun write-arm-unit (unit stream)
  (if *a64-listing*
      (write-string (a64-unit-listing unit) stream)
      (assert (null (a64-unit-listing unit))))
  (with-open-file (out (make-pathname :type "decoded" :defaults (pathname stream))
                       :direction :output :if-exists :supersede)
    (assert (zerop (egcl-disasm:list-a64 (a64-unit-text unit) (a64-unit-maps unit) out))))
  (loop for type in '("text" "maps")
        for data in (list (a64-unit-text unit) (a64-unit-maps unit))
        do (with-open-file (out (make-pathname :type type :defaults (pathname stream))
                                :direction :output :element-type '(unsigned-byte 8)
                                :if-exists :supersede)
             (write-sequence data out))))
