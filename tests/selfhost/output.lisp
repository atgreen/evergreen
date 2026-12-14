;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defmacro host-string ()
  (with-output-to-string (out)
    (write-char #\A out)
    (write-string "BC" out)))

(defun main ()
  (let ((count 0))
    (values (host-string)
            (with-output-to-string (out nil :element-type (progn (incf count) 'character))
              (declare (ignorable out))
              (write-char #\A out)
              (write-string (with-output-to-string (inner) (write-string "BC" inner)) out)
              (values 1 2))
            count (with-output-to-string (out) (declare (ignore out))))))
