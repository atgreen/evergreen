;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Each top-level form prints one line. run.sh compares with allocation.expected.
;;;
;;; Threads allocate every kind of object their allocation buffers hold,
;;; keep a sample across forced and natural collections, and check every
;;; kept object afterwards. A buffer filler, a missed retire or a lost
;;; forwarding address shows up as a wrong count or sum.

(defpackage :allocation-tests (:use :cl))
(in-package :allocation-tests)

(defmacro check (name form) `(format t "~A ~S~%" ,name (handler-case ,form (error (e) (list :error (type-of e))))))

(defstruct item a b c)

(defun spawn (n fn) (loop for k below n collect (let ((k k)) (egcl-thread:make-thread (lambda () (funcall fn k))))))
(defun join-all (threads) (mapcar #'egcl-thread:join-thread threads))

;; One object of each buffer kind, derived from I, and its checksum.
(defun make-one (i)
  (case (mod i 5)
    (0 (vector i (1+ i) (+ i 2)))
    (1 (make-string 3 :initial-element (code-char (+ 65 (mod i 26)))))
    (2 (make-item :a i :b (list i) :c (* 2 i)))
    (3 (let ((j i)) (lambda () j)))
    (t (+ 0.5d0 i))))

(defun sum-one (o)
  (etypecase o
    (simple-vector (reduce #'+ o))
    (string (* 3 (char-code (char o 0))))
    (item (+ (item-a o) (car (item-b o)) (item-c o)))
    (function (funcall o))
    (double-float (floor o))))

(defun expected (i)
  (case (mod i 5)
    (0 (+ (* 3 i) 3))
    (1 (* 3 (+ 65 (mod i 26))))
    (2 (* 4 i))
    (3 i)
    (t i)))

;; Keep every 97th object; collect now and then on some threads.
(defun churn (k n)
  (let ((kept nil))
    (dotimes (i n)
      (let ((o (make-one i)))
        (when (zerop (mod i 97)) (push (cons i o) kept)))
      (when (and (evenp k) (zerop (mod i 20000)))
        (egcl-ext:gc :full (zerop (mod i 60000)))))
    (loop for (i . o) in kept count (/= (sum-one o) (expected i)))))

(check "kept" (join-all (spawn 8 (lambda (k) (churn k 100000)))))

;; Young objects stored into one shared old vector from every thread.
(defvar *shared* (make-array 800 :initial-element nil))
(egcl-ext:gc :full t)
(check "barrier" (progn
                   (join-all (spawn 8 (lambda (k)
                                        (dotimes (round 20)
                                          (dotimes (j 100)
                                            (setf (svref *shared* (+ (* k 100) j)) (make-one (+ (* round 1000) j))))
                                          (dotimes (i 2000) (make-one i))))))
                   (egcl-ext:gc :full t)
                   (loop for k below 8 sum
                     (loop for j below 100 count
                       (/= (sum-one (svref *shared* (+ (* k 100) j))) (expected (+ 19000 j)))))))

;; Objects outlive the thread that allocated them.
(check "outlive" (let ((results (join-all (spawn 4 (lambda (k) (loop for i below 500 collect (make-one (+ (* k 500) i))))))))
                   (egcl-ext:gc :full t)
                   (loop for list in results for k from 0 sum
                     (loop for o in list for i from (* k 500) count (/= (sum-one o) (expected i))))))

;; Large objects take the boxed path beside small ones in buffers.
(check "large" (join-all (spawn 4 (lambda (k)
                                    (let ((big (loop repeat 20 collect (make-array 4000 :initial-element k)))
                                          (small (loop for i below 2000 collect (make-one i))))
                                      (egcl-ext:gc)
                                      (list (reduce #'+ (mapcar (lambda (v) (aref v 3999)) big))
                                            (loop for o in small for i from 0 count (/= (sum-one o) (expected i)))))))))

;; Fixnum division boxes its #(quotient remainder) pair in each thread's
;; buffer, without the heap lock. Check every rounding mode's defining
;; property, and the one fixnum quotient that needs a bignum.
(defun division-errors (k)
  (let ((errors 0))
    (flet ((bad () (incf errors)))
      (loop for n from (- (* k 7919) 20000) below (+ (* k 7919) 20000) do
        (dolist (d '(1 -1 2 -2 3 -7 10 1000 -1000))
          (multiple-value-bind (q r) (floor n d)
            (unless (and (= n (+ (* q d) r)) (or (zerop r) (eq (minusp r) (minusp d)))) (bad)))
          (multiple-value-bind (q r) (ceiling n d)
            (unless (and (= n (+ (* q d) r)) (or (zerop r) (not (eq (minusp r) (minusp d))))) (bad)))
          (multiple-value-bind (q r) (truncate n d)
            (unless (and (= n (+ (* q d) r)) (or (zerop r) (eq (minusp r) (minusp n)))) (bad)))
          (multiple-value-bind (q r) (round n d)
            (unless (and (= n (+ (* q d) r))
                         (<= (* 2 (abs r)) (abs d))
                         (or (< (* 2 (abs r)) (abs d)) (evenp q)))
              (bad)))
          (unless (= (mod n d) (nth-value 1 (floor n d))) (bad))))
      (unless (= (floor most-negative-fixnum -1) (- most-negative-fixnum)) (bad)))
    errors))

(check "divide" (join-all (spawn 8 #'division-errors)))
