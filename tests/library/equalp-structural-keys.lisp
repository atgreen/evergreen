;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defstruct equalp-key name data)
(defun structural-key-check (a b)
  (let ((table (make-hash-table :test 'equalp :size 1)))
    (setf (gethash a table) :first)
    (let ((before (gethash b table)))
      (setf (gethash b table) :second)
      (let ((count (hash-table-count table)))
        (dotimes (i 512) (setf (gethash i table) i))
        #+egcl (egcl-ext:gc :full t)
        #+sbcl (sb-ext:gc :full t)
        (list (equalp a b) before count (gethash a table)
              (remhash b table) (gethash a table) (hash-table-count table))))))
(structural-key-check (make-equalp-key :name "foo" :data 1) (make-equalp-key :name "FOO" :data 1d0))
(structural-key-check (make-array '(2 2) :initial-element 1) (make-array '(2 2) :initial-element 1.0))
(structural-key-check (list (make-equalp-key :data (make-array nil :initial-element "a"))) (list (make-equalp-key :data (make-array nil :initial-element "A"))))
(structural-key-check (make-array '(0 3)) (make-array '(0 3)))
(structural-key-check (make-array '(2 2) :adjustable t :initial-element 1) (make-array '(2 2) :initial-element 1))
;; Lookup by the identical key must terminate even when it contains itself.
(let ((table (make-hash-table :test 'equalp))
      (key (make-equalp-key))
      (array (make-array '(1 1))))
  (setf (equalp-key-data key) array (aref array 0 0) key
        (gethash key table) :found)
  (gethash key table))
