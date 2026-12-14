;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(egcl.xc::linked-core 0 1)
(egcl.xc::linked-core (1+ (length (aref (symbol-value 'egcl.xc::*linked-core*) 1))) 1)
(egcl.xc::linked-core 1 2)
(let ((egcl.abi::*profile-t1* :arithmetic)
      (count (length (aref (symbol-value 'egcl.xc::*linked-core*) 1))))
  (declare (special egcl.abi::*profile-t1*))
  (with-open-file (out "reemit.bin" :direction :output :element-type '(unsigned-byte 8)
                        :if-exists :supersede :if-does-not-exist :create)
    (dotimes (i count)
      (let* ((id (1+ i))
             (bytes (egcl.xc::emit-core-t1 (egcl.xc::linked-core id 1) id 1))
             (header (make-array 4 :adjustable t :fill-pointer 0)))
        (egcl.xc::fasl-word header (length bytes))
        (write-sequence header out)
        (write-sequence bytes out))))
  count)
