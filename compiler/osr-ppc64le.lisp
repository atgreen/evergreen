;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; On-stack replacement for Linux ppc64le in the EGC1 format. Load after osr.lisp and
;;; assigned-ppc64le.lisp. The T1 checkpoint at a loop header returns the
;;; address of an entry stub in the assigned body (osr.lisp). The port's
;;; T2-TARGET supplies the stub's prologue, zero register and resize.
(in-package #:egcl.xc)

(setf egcl.abi::*osr-compiler* (port-osr-compiler :ppc64le))
