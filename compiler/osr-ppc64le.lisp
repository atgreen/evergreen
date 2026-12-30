;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux ppc64le in the EGC1 format. Load after osr.lisp and
;;; assigned-ppc64le.lisp. The T1 checkpoint at a loop header returns the address
;;; of an entry stub in the assigned body. The stub resizes the frame,
;;; imports the header's values from canonical homes into their
;;; assigned registers or spills, and enters the loop (osr.lisp).
(in-package #:egcl.xc)

;; r3 and r12 are the transition registers; r0 initializes spills.
(register-osr-port
 (make-osr-port
  :target :ppc64le
  :prologue (lambda (c homes depth)
              (egcl.abi::ppc-li c 3 homes)                      ; LI r3,HOMES
              (check-type depth (unsigned-byte 15))
              (egcl.abi::ppc-li c 12 depth))                    ; LI r12,DEPTH
  :resize #'resize-assigned-frame-ppc64le
  :zero (lambda (c spills) (when (plusp spills) (egcl.abi::ppc-li c 0 0)) 0)
  :scratch 3
  :branch (lambda (c label) (egcl.abi::ppc-branch c :al label))
  :emit #'emit-assigned-ppc64le))

(setf egcl.abi::*osr-compiler* (port-osr-compiler :ppc64le))
