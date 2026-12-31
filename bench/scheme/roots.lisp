;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Report resident EGCL code sizes after promotion. No wall clock timing.
(in-package :cl-user)

(defun third-range (first)
  (if first 1/3 2/3))

(defun smaller (x y)
  (< x y))

(defun warm (n)
  (dotimes (i n)
    (assert (not (smaller i i)))
    (assert (eql 1/3 (third-range i)))))

(let ((names '(third-range smaller)))
  (loop repeat 50
        do (warm 25000) (sleep 0.03)
        until (every (lambda (name) (eql 2 (egcl-ext:function-tier name))) names))
  (dolist (name names)
    (write (list name (egcl-ext:explain-optimization name)))
    (terpri)
    (assert (eql 2 (egcl-ext:function-tier name)))))

(let ((a (third-range t)) (b (third-range nil)))
  (egcl-ext:gc :full t)
  (assert (and (= a 1/3) (= b 2/3) (smaller a b))))
(egcl::%exit 0)
