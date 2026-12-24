;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SBCL adapter for the shared T1 file compiler.
(in-package #:egcl.xc)

(defun cross-unit (path)
  (let* ((w (make-world :features
                        (if (eq egcl.abi::*target-os* :windows)
                            '(:egcl :common-lisp :package-local-nicknames :windows :win32 :x86-64 :64-bit :little-endian)
                            '(:egcl :common-lisp :package-local-nicknames :unix :linux :x86-64 :64-bit :little-endian))))
         (s (new-session w)))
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
        (string (blob (sb-ext:string-to-octets field :external-format :utf-8)))
        (vector (blob (coerce field '(simple-array (unsigned-byte 8) (*)))))))))

(let ((*standard-output* *error-output*)
      (out (sb-sys:make-fd-stream 1 :output t :element-type '(unsigned-byte 8))))
  (handler-case
      (progn (write-cross-unit (cross-unit (third sb-ext:*posix-argv*)) out)
             (finish-output out))
    (error (e)
      (format *error-output* "egcl: ~A~%" e)
      (sb-ext:exit :code 1))))
