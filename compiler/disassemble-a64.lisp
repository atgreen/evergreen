;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Host tool for an A64 code vector or a snapshot of installed text.
(load (merge-pathnames "../lisp/disasm-a64.lisp" *load-truename*))

(defun read-octets (file)
  (with-open-file (in file :element-type '(unsigned-byte 8))
    (let ((bytes (make-array (file-length in) :element-type '(unsigned-byte 8))))
      (assert (= (read-sequence bytes in) (length bytes)))
      bytes)))

(destructuring-bind (program text &optional maps) sb-ext:*posix-argv*
  (declare (ignore program))
  (let ((unknown (egcl-disasm:list-a64 (read-octets text) (when maps (read-octets maps)))))
    (unless (zerop unknown)
      (format *error-output* "~D unknown A64 words~%" unknown)
      (sb-ext:exit :code 1))))
