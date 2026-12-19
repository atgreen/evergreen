;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Compression, ported from Miser's tests/bench/benchmarks/compression:
;;;; gzip each corpus file with Salza2 and inflate it again with Chipz.
(in-package :bench-app)

(defun run ()
  (let ((compressed 0))
    (dolist (bytes *corpus*)
      (let* ((gzip (salza2:compress-data bytes 'salza2:gzip-compressor))
             (decoded (chipz:decompress nil 'chipz:gzip gzip)))
        (incf compressed (length gzip))
        (unless (and (plusp (length bytes)) (equalp bytes decoded))
          (error "Failed to round-trip a corpus file."))))
    (unless (= compressed 449590)
      (error "Unexpected compressed size ~D." compressed))))
