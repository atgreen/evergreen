;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux s390x. Load after osr.lisp and
;;; assigned-s390x.lisp. The T1 checkpoint at a loop header returns the address
;;; of an entry stub in the assigned body. The stub resizes the frame,
;;; imports the header's values from canonical homes into their
;;; assigned registers or spills, and enters the loop (osr.lisp).
(in-package #:egcl.xc)

;; R2 and R8 are the transition registers; R2 then initializes spills.
(register-osr-port
 (make-osr-port
  :target :s390x
  :prologue (lambda (c homes depth)
              (egcl.abi::s390-ril c #xc01 2 homes)              ; LGFI R2,HOMES
              (egcl.abi::s390-ril c #xc01 8 depth))             ; LGFI R8,DEPTH
  :resize #'resize-assigned-frame-s390x
  :zero (lambda (c spills) (declare (ignore spills)) (egcl.abi::s390-lghi c 2 0) 2)
  :scratch 2
  :branch (lambda (c label) (egcl.abi::s390-branch c 15 label))
  :emit #'emit-assigned-s390x))

(setf egcl.abi::*osr-compiler* (port-osr-compiler :s390x))
