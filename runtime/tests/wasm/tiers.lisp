;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Hot functions reach T2, and a failed guard there gives what T1 gives.
;;;   node runtime/wasm/egcl.mjs EGCL --load runtime/tests/wasm/tiers.lisp

(defpackage #:tiers (:use #:cl))
(in-package #:tiers)

(defvar *failures* 0)
(defun check (name got want)
  (unless (equal got want)
    (incf *failures*)
    (format t "~A: got ~S, not ~S~%" name got want)))

(defun tier (name) (egcl-ext:function-tier name))

(defun sum (vector start)
  (let ((total start))
    (dotimes (i (length vector) total) (setf total (+ total (svref vector i))))))
(defun add (x y) (+ x y))
(defun scale (x) (* x 10000000000000000000000))
(defun build (n) (let ((list nil)) (dotimes (i n list) (push (cons i (add i 1)) list))))
(defun blend (x y) (+ (* x 0.5d0) (- y x)))
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))

(defun attempt (function &rest arguments)
  (handler-case (apply function arguments)
    (type-error (e) (list :type-error (type-error-datum e)))))

(defun results ()
  (list (sum (vector 1 2 3) 0)
        (sum (vector 1 2 3) most-positive-fixnum)
        (sum (vector 1 2.5d0 1/2) 0)
        (attempt 'sum (vector 1 'a) 0)
        (attempt 'sum 7 0)
        (add most-positive-fixnum 1)
        (add 1/2 1/2)
        (attempt 'add 1 'b)
        (scale 3) (scale 1/2)
        (loop for x in (list 1.5d0 -0d0 1d-308 most-positive-double-float 3 1/3 2.5f0)
              collect (blend x 2.5d0) collect (blend 1d0 x) collect (blend x x))
        (handler-case (blend most-positive-double-float most-negative-double-float)
          (floating-point-overflow () :overflow))
        (build 3)
        (fib 15)))

(defvar *names* '(sum add scale blend build fib))
(defvar *cold* (results))
(dolist (name *names*) (check name (tier name) 1))

;; Vectors and lists that these make also move during the promotions.
(let ((vector (make-array 1000 :initial-element 1)))
  (dotimes (i 2000) (sum vector i))
  (dotimes (i 1000000) (add i i))
  (dotimes (i 1000000) (scale i))
  (dotimes (i 1000000) (blend 1d0 2d0))
  (dotimes (i 200) (build 1000))
  (fib 25))

(dolist (name *names*) (check name (tier name) 2))
(check 'results (results) *cold*)
;; DISASSEMBLE lists the WebAssembly instructions of the installed body.
(defun listed (name)
  (let ((text (with-output-to-string (*standard-output*) (disassemble name))))
    (list (and (search " wasm64 (" text) t)
          (and (search "i64.add" text) t)
          (and (search "; (+ X Y)" text) t)
          (search ".byte" text)
          (subseq text (- (length text) 5)))))
(check 'listing-t2 (cons (and (search " T2 wasm64 (" (with-output-to-string (*standard-output*)
                                                       (disassemble 'add)))
                              t)
                         (listed 'add))
       (list t t t t nil (format nil " end~%")))
;; A new definition starts again in T1.
(defun add (x y) (- x y))
(check 'redefined (list (tier 'add) (add 5 3)) '(1 2))
(check 'listing-t1 (and (search " T1 wasm64 (" (with-output-to-string (*standard-output*)
                                                 (disassemble 'add)))
                        t)
       t)

(format t "~:[Tiers: ~D failed~;Tiers: all passed~]~%" (zerop *failures*) *failures*)
