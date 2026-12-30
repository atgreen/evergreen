;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Facts valid on successful speculative paths. An integer interval is
;;; an inclusive pair, a simple vector carries a minimum length, NIL is top.
(in-package #:egcl.xc)

(defconstant +fix-low+ -4611686018427387904)
(defconstant +fix-high+ 4611686018427387903)
(defun fix-range (&optional (lo +fix-low+) (hi +fix-high+))
  (if (<= +fix-low+ lo hi +fix-high+) (cons lo hi)
      (cons +fix-low+ +fix-high+)))
(defun integer-fact-p (x) (integerp (car x)))
(defun vector-fact-p (x) (eq (car x) :vector))

(defun merge-fact (old incoming &optional widen)
  ;; A growing induction range must converge even on an unbounded loop.
  (cond ((equal old incoming) old)
        ((and (integer-fact-p old) (integer-fact-p incoming))
         (fix-range (if (and widen (< (car incoming) (car old))) +fix-low+
                        (min (car old) (car incoming)))
                    (if (and widen (> (cdr incoming) (cdr old))) +fix-high+
                        (max (cdr old) (cdr incoming)))))
        ((and (vector-fact-p old) (vector-fact-p incoming))
         (cons :vector (min (cdr old) (cdr incoming))))))

(defun range-endpoint (op x y)
  ;; Keep the bound check itself in range, including subtraction of MIN.
  (ecase op
    (:add (when (if (minusp y) (>= x (- +fix-low+ y)) (<= x (- +fix-high+ y)))
            (+ x y)))
    (:sub (when (if (minusp y) (<= x (+ +fix-high+ y)) (>= x (+ +fix-low+ y)))
            (- x y)))))

;;; Exact bounds through LOGAND, LOGIOR and LOGXOR (Hacker's Delight
;;; 4-3). Each function takes 62-bit unsigned intervals [A,B] and [C,D]
;;; and scans from the top bit for the one change to a bound that moves
;;; the result furthest.
(defmacro do-interval-bits ((m) &body body)
  `(loop for ,m = #x2000000000000000 then (ash ,m -1) until (zerop ,m) do (progn ,@body)))

(defun interval-min-or (a b c d)
  (do-interval-bits (m)
    (cond ((/= 0 (logand (lognot a) c m))
           (let ((temp (logand (logior a m) (- m)))) (when (<= temp b) (setf a temp) (return))))
          ((/= 0 (logand a (lognot c) m))
           (let ((temp (logand (logior c m) (- m)))) (when (<= temp d) (setf c temp) (return))))))
  (logior a c))

(defun interval-max-or (a b c d)
  (do-interval-bits (m)
    (when (/= 0 (logand b d m))
      (let ((temp (logior (- b m) (1- m)))) (when (>= temp a) (setf b temp) (return)))
      (let ((temp (logior (- d m) (1- m)))) (when (>= temp c) (setf d temp) (return)))))
  (logior b d))

(defun interval-min-and (a b c d)
  (do-interval-bits (m)
    (when (/= 0 (logand (lognot a) (lognot c) m))
      (let ((temp (logand (logior a m) (- m)))) (when (<= temp b) (setf a temp) (return)))
      (let ((temp (logand (logior c m) (- m)))) (when (<= temp d) (setf c temp) (return)))))
  (logand a c))

(defun interval-max-and (a b c d)
  (do-interval-bits (m)
    (cond ((/= 0 (logand b (lognot d) m))
           (let ((temp (logior (logand b (lognot m)) (1- m)))) (when (>= temp a) (setf b temp) (return))))
          ((/= 0 (logand (lognot b) d m))
           (let ((temp (logior (logand d (lognot m)) (1- m)))) (when (>= temp c) (setf d temp) (return))))))
  (logand b d))

(defun interval-min-xor (a b c d)
  ;; As MIN-OR, but every reachable change helps.
  (do-interval-bits (m)
    (cond ((/= 0 (logand (lognot a) c m))
           (let ((temp (logand (logior a m) (- m)))) (when (<= temp b) (setf a temp))))
          ((/= 0 (logand a (lognot c) m))
           (let ((temp (logand (logior c m) (- m)))) (when (<= temp d) (setf c temp))))))
  (logxor a c))

(defun interval-max-xor (a b c d)
  (do-interval-bits (m)
    (when (/= 0 (logand b d m))
      (let ((temp (logior (- b m) (1- m))))
        (if (>= temp a)
            (setf b temp)
            (let ((temp (logior (- d m) (1- m)))) (when (>= temp c) (setf d temp)))))))
  (logxor b d))

(defun bitwise-range (op x y)
  "Exact bounds of LOGAND, LOGIOR or LOGXOR over fixnum intervals X and Y."
  ;; Split each interval at zero. A part has one sign bit, and its low 62
  ;; bits rise with its value, so the unsigned bounds apply to them. The
  ;; operation on the two sign bits gives the sign of every result.
  (flet ((parts (range)
           (destructuring-bind (lo . hi) range
             (remove nil (list (and (minusp lo) (list 1 (- lo +fix-low+) (- (min hi -1) +fix-low+)))
                               (and (>= hi 0) (list 0 (max lo 0) hi))))))
         (apply-op (a b) (ecase op (:logand (logand a b)) (:logior (logior a b)) (:logxor (logxor a b)))))
    (let (low high)
      (dolist (p (parts x) (cons low high))
        (dolist (q (parts y))
          (destructuring-bind ((s a b) (u c d)) (list p q)
            (let ((bias (if (= 1 (apply-op s u)) +fix-low+ 0))
                  (least (ecase op
                           (:logand (interval-min-and a b c d))
                           (:logior (interval-min-or a b c d))
                           (:logxor (interval-min-xor a b c d))))
                  (most (ecase op
                          (:logand (interval-max-and a b c d))
                          (:logior (interval-max-or a b c d))
                          (:logxor (interval-max-xor a b c d)))))
              (setf low (min (or low (+ least bias)) (+ least bias))
                    high (max (or high (+ most bias)) (+ most bias))))))))))

(defun numeric-range (op left right)
  "Return the successful interval and whether overflow is impossible."
  (let ((a (if (integer-fact-p left) left (fix-range)))
        (b (if (integer-fact-p right) right (fix-range))))
    (when (eq op :logand)
      (return-from numeric-range
        (values (if (and (integer-fact-p left) (integer-fact-p right))
                    (bitwise-range :logand a b)
                    ;; Without two proven inputs, only a nonnegative one
                    ;; bounds the result.
                    (if (or (>= (car a) 0) (>= (car b) 0))
                        (fix-range 0 (min (if (minusp (car a)) +fix-high+ (cdr a))
                                          (if (minusp (car b)) +fix-high+ (cdr b))))
                        (fix-range)))
                t)))
    (let ((lo (range-endpoint op (car a) (if (eq op :add) (car b) (cdr b))))
          (hi (range-endpoint op (cdr a) (if (eq op :add) (cdr b) (car b)))))
      (if (and lo hi) (values (cons lo hi) t) (values (fix-range) nil)))))
