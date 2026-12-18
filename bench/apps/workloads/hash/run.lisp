;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; EQUAL hash tables with freshly consed string keys: insert, look up, delete.
(in-package :bench-app)

(defun key (i)
  (concatenate 'string "key-" (princ-to-string i)))

(defun run ()
  (let ((table (make-hash-table :test 'equal)) (sum 0))
    (dotimes (i 200000)
      (setf (gethash (key i) table) i))
    (dotimes (i 200000)
      (incf sum (gethash (key i) table)))
    (dotimes (i 100000)
      (remhash (key (* 2 i)) table))
    (unless (and (= sum 19999900000) (= (hash-table-count table) 100000))
      (error "Wrong hash table totals."))))
