;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Load the production AArch64 compiler, as build-cross.sh does: the
;;; T1 templates and the assigned T2 bridge over the :AARCH64 bank.
;;; sbcl --script FILE ABI.LISP OUTPUT-DIRECTORY
(load (second sb-ext:*posix-argv*))
(setf egcl.abi::*target-architecture* :aarch64 egcl.abi::*target-os* :linux)
(dolist (file '("core" "template" "template-risc" "template-arm64"
                "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/places" "bootstrap/cltl2"
                "front" "facts" "cfg" "pruned" "loops" "ranges" "select" "regalloc" "live"
                "assign" "assigned" "rewrites" "assigned-risc" "assigned-aarch64" "osr"
                "inline" "profiles"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)
(assert (eq egcl.abi::*machine-target* :aarch64))
(load "../profile-path.lisp")

;; The production logical-immediate encoder against an independent decoder:
;; every nonempty proper run in a repeated power-of-two element.
(load "../../lisp/disasm-a64.lisp")
(loop for size in '(2 4 8 16 32 64)
      for copies = (/ #xffffffffffffffff (1- (ash 1 size))) do
  (loop for ones from 1 below size for run = (1- (ash 1 ones)) do
    (dotimes (rotation size)
      (let* ((bits (logior (ash run rotation) (ash run (- rotation size))))
             (mask (* copies (ldb (byte size 0) bits))))
        (assert (= mask (egcl-disasm::a64-logical
                         (egcl.abi::a64-logical-immediate mask))))))))
(assert (null (egcl.abi::a64-logical-immediate 0)))

;;; Each unit N is unitN.obj. A T2 or OSR body also has unitN.base, the
;;; T1 baseline that its exits resume in. moving.rs installs both.
(defun save-object (id type bytes)
  (with-open-file (out (format nil "~A/unit~D.~A" (third sb-ext:*posix-argv*) id type)
                       :direction :output :element-type '(unsigned-byte 8)
                       :if-exists :supersede)
    (write-sequence bytes out)))

(defun save-t1 (id core &optional (definition id) (revision 1))
  (save-object id "obj" (emit-core-t1 core definition revision)))

(defun save-t2 (id machine)
  (let ((cfg (machine-function-cfg machine)))
    (save-object id "base" (emit-core-t1 (or (cfg-original cfg) (cfg-core cfg))
                                         (cfg-definition cfg) (cfg-revision cfg)))
    (save-object id "obj" (emit-assigned-aarch64 machine))))

(defun save-osr (id core &key (definition id) (bank (register-bank :aarch64)))
  (multiple-value-bind (base hot) (compile-osr-pair-for :aarch64 core definition 1 bank)
    (save-object id "base" base)
    (save-object id "obj" hot)))
