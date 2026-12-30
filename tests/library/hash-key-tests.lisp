;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Each table test decides key identity on lookup, replacement and removal.
(let ((h (make-hash-table :test 'eq))) (setf (gethash 'a h) 1 (gethash 'a h) 2) (list (gethash 'a h) (hash-table-count h) (remhash 'a h) (hash-table-count h)))
(let ((h (make-hash-table :test 'eql))) (setf (gethash (expt 2 70) h) 1 (gethash 1.5d0 h) 2) (list (gethash (expt 2 70) h) (gethash 1.5d0 h) (gethash 1.5 h) (remhash (expt 2 70) h) (hash-table-count h)))
(let ((h (make-hash-table :test 'equal))) (setf (gethash (list "a" 1) h) 1 (gethash (copy-seq "ab") h) 2) (list (gethash (list "a" 1) h) (gethash "ab" h) (gethash "AB" h) (remhash "ab" h) (hash-table-count h)))
(let ((h (make-hash-table :test 'equalp))) (setf (gethash "Ab" h) 1 (gethash #(1 2.0) h) 2) (list (gethash "aB" h) (gethash (vector 1.0 2) h) (remhash "AB" h) (hash-table-count h)))
(let ((h (make-hash-table :test 'equal :synchronized t))) (setf (gethash "k" h) 1 (gethash (copy-seq "k") h) 2) (list (gethash "k" h) (hash-table-count h) (remhash "k" h) (hash-table-count (clrhash h))))
(let ((h (make-hash-table :test (quote equal) :weakness :value)) (v (list 1))) (setf (gethash "w" h) v (gethash (copy-seq "w") h) v) (list (gethash "w" h) (hash-table-count h) (remhash "w" h) (hash-table-count h)))
