;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux AArch64 in the EGC1 format. Load after osr.lisp and
;;; assigned-aarch64.lisp. The T1 checkpoint at a loop header returns the address
;;; of an entry stub in the assigned body. The stub resizes the frame,
;;; imports the header's values from canonical homes into their
;;; assigned registers or spills, and enters the loop (osr.lisp).
(in-package #:egcl.xc)

;; X0 and X9 are the transition registers; XZR initializes spills.
(register-osr-port
 (make-osr-port
  :target :aarch64
  :prologue (lambda (c homes depth)
              (egcl.abi::a64-movz c 0 homes)                    ; MOVZ X0,HOMES
              (check-type depth (unsigned-byte 16))
              (egcl.abi::a64-movz c 9 depth))                   ; MOVZ X9,DEPTH
  :resize #'resize-assigned-frame-aarch64
  :zero (lambda (c spills) (declare (ignore c spills)) egcl.abi::+a64-zr+)
  :scratch 0
  :branch (lambda (c label) (egcl.abi::a64-branch c :al label))
  :emit #'emit-assigned-aarch64))

(setf egcl.abi::*osr-compiler* (port-osr-compiler :aarch64))
