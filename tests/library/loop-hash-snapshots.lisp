;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; LOOP hash iteration snapshots keys, values or both. Sort results so
;; the comparison with SBCL does not depend on table order.
(defparameter *squares* (let ((h (make-hash-table))) (dotimes (i 40 h) (setf (gethash i h) (* i i)))))
(sort (loop for k being the hash-keys of *squares* using (hash-value v) collect (+ (* 1000 k) v)) #'<)
(sort (loop for v being the hash-values of *squares* collect v) #'<)
(sort (loop for v being each hash-value in *squares* using (hash-key k) collect (- v k)) #'<)
(sort (loop for k being the hash-keys of *squares* collect k) #'<)
(let ((sum 0)) (maphash (lambda (k v) (incf sum (+ k v))) *squares*) sum)
;; The current entry may be removed or updated during the traversal.
(let ((h (make-hash-table))) (dotimes (i 20) (setf (gethash i h) i)) (loop for k being the hash-keys of h using (hash-value v) do (if (evenp k) (remhash k h) (setf (gethash k h) (* 10 v)))) (sort (loop for k being the hash-keys of h using (hash-value v) collect (list k v)) #'< :key #'first))
(let ((h (make-hash-table :test 'equal))) (setf (gethash "a" h) 1 (gethash "b" h) 2) (maphash (lambda (k v) (setf (gethash k h) (+ v 100))) h) (sort (loop for k being the hash-keys of h using (hash-value v) collect (list k v)) #'string< :key #'first))
(let ((h (make-hash-table :synchronized t))) (setf (gethash :a h) 1 (gethash :b h) 2) (sort (loop for k being the hash-keys of h using (hash-value v) collect (list k v)) #'string< :key (lambda (e) (symbol-name (first e)))))
(let* ((keep (list 1)) (h (make-hash-table :weakness :value))) (setf (gethash :kept h) keep) (loop for k being the hash-keys of h using (hash-value v) collect (list k v)))
(loop for k being the hash-keys of (make-hash-table) using (hash-value v) collect (list k v))
