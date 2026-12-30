;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Host adapter for the shared T1 file compiler: SBCL, or an earlier
;;; EGCL where SBCL has no port (legacy-host.lisp).
(in-package #:egcl.xc)

(defun cross-unit (path)
  (let* ((w (make-world :features
                        (append '(:egcl :common-lisp :ansi-cl :package-local-nicknames)
                                (case egcl.abi::*target-os*
                                  (:windows '(:windows :win32))
                                  ;; Pathnames and shells of Unix, but no kernel.
                                  (:wasm '(:unix))
                                  (t '(:unix :linux)))
                                (case egcl.abi::*target-architecture*
                                  (:s390x '(:s390x :64-bit :big-endian))
                                  (:aarch64 '(:arm64 :64-bit :little-endian))
                                  (:ppc64le '(:ppc64 :ppc64le :64-bit :little-endian))
                                  (:wasm64 '(:wasm64 :64-bit :little-endian))
                                  (t '(:x86-64 :64-bit :little-endian))))))
         (s (new-session w)))
    ;; The assembler in the compiler source packs constant register fields
    ;; while expanding macros, before any target library can be called.
    (flet ((bind (name fn) (setf (gethash (standard-name s name) (session-helpers s)) fn)))
      (bind "ASH" #'ash)
      (bind "LOGAND" #'logand)
      (bind "NREVERSE" #'nreverse))
    (install-conditionals s)
    (with-open-file (in path :external-format :utf-8)
      (multiple-value-bind (objects entry names slots) (cold-objects s in)
        (cold-unit-fields s objects entry names slots)))))

(defun write-cross-unit (fields out)
  (labels ((word (n)
             (check-type n (unsigned-byte 32))
             (dotimes (i 4) (write-byte (ldb (byte 8 (* 8 i)) n) out)))
           (blob (bytes) (word (length bytes)) (write-sequence bytes out)))
    (loop for field across fields do
      (etypecase field
        (integer (word field))
        (string (blob (host-utf-8-octets field)))
        (vector (blob (coerce field '(simple-array (unsigned-byte 8) (*)))))))))

(let ((*standard-output* *error-output*)
      (out (host-binary-output)))
  (handler-case
      (progn (write-cross-unit (cross-unit (third (host-argv))) out)
             (finish-output out)
             (host-close-binary-output out))
    (error (e)
      (format *error-output* "egcl: ~A~%" e)
      (host-exit 1))))
