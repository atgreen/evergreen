;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; MAPHASH and EQUALP timings for library code that the T2 simple
;;; vector proof changes. Runs on EGCL and SBCL unchanged:
;;;   target/release/egcl < bench/sort/maphash-equalp.lisp
;;; Each line prints a case name and the best of five runs in microseconds.

(defun time-case (name reps thunk)
  (let ((best nil))
    (dotimes (r 5)
      (let ((start (get-internal-real-time)))
        (dotimes (k reps) (funcall thunk))
        (let ((us (/ (* 1000000 (- (get-internal-real-time) start))
                     (* reps internal-time-units-per-second))))
          (when (or (null best) (< us best)) (setf best us)))))
    (format t "~a ~,1f us~%" name (float best))))

(defparameter *table*
  (let ((h (make-hash-table)))
    (dotimes (i 100000 h) (setf (gethash i h) (* 2 i)))))

(defun table-sum (h)
  (let ((sum 0))
    (maphash (lambda (k v) (setf sum (+ sum k v))) h)
    sum))

(defparameter *left* (let ((v (make-array 2000))) (dotimes (i 2000 v) (setf (aref v i) (list i "Abc" #\x 1.5)))))
(defparameter *right* (let ((v (make-array 2000))) (dotimes (i 2000 v) (setf (aref v i) (list i "aBC" #\X 1.5)))))

(assert (= (table-sum *table*) (* 3 (/ (* 99999 100000) 2))))
(assert (equalp *left* *right*))
(time-case "maphash 100000 entries" 20 (lambda () (table-sum *table*)))
(time-case "equalp 2000 nested elements" 200 (lambda () (equalp *left* *right*)))
