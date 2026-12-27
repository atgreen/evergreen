;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Loaded first when a bootstrap Lisp other than SBCL runs the cross
;;; compiler, such as EGCL 0.0.10 on s390x. Such a host is not the target
;;; EGCL, so hide :EGCL from target-only branches and announce :EGCL-HOST
;;; for the host boundary in world.lisp instead.
(when (member :egcl *features*)
  (setf *features* (cons :egcl-host (remove :egcl *features*))))

;;; The float transport in literals.lisp names the target's raw bit
;;; operations. Supply them through the portable IEEE 754 encoders in
;;; world.lisp, which are resolved when first called.
;;;
;;; A global function, not FLET: EGCL 0.0.10 loses a local function
;;; captured by a closure that is stored as a global definition.
(defun cl-user::%legacy-host-call (name &rest arguments)
  (apply (symbol-function (find-symbol name "EGCL.XC")) arguments))

(unless (find-package "EGCL-PRIM")
  (make-package "EGCL-PRIM" :use '("COMMON-LISP"))
  (dolist (name '("SINGLE-BITS" "BITS-SINGLE" "DOUBLE-LOW" "DOUBLE-HIGH" "WORDS-DOUBLE"))
    (export (intern name "EGCL-PRIM") "EGCL-PRIM"))
  (setf (symbol-function (find-symbol "SINGLE-BITS" "EGCL-PRIM"))
        (lambda (x) (cl-user::%legacy-host-call "HOST-SINGLE-FLOAT-BITS" x))
        (symbol-function (find-symbol "BITS-SINGLE" "EGCL-PRIM"))
        (lambda (bits) (cl-user::%legacy-host-call "HOST-MAKE-SINGLE-FLOAT" bits))
        (symbol-function (find-symbol "DOUBLE-LOW" "EGCL-PRIM"))
        (lambda (x) (ldb (byte 32 0) (cl-user::%legacy-host-call "HOST-DOUBLE-FLOAT-BITS" x)))
        (symbol-function (find-symbol "DOUBLE-HIGH" "EGCL-PRIM"))
        (lambda (x) (ldb (byte 32 32) (cl-user::%legacy-host-call "HOST-DOUBLE-FLOAT-BITS" x)))
        (symbol-function (find-symbol "WORDS-DOUBLE" "EGCL-PRIM"))
        (lambda (low high)
          (cl-user::%legacy-host-call "HOST-MAKE-DOUBLE-FLOAT"
                                      (logior (ash (ldb (byte 32 0) high) 32) (ldb (byte 32 0) low))))))
