;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(defun extract-low (width x) (ldb (byte width 0) x))
(loop for width in '(0 1 6 31 32 61 62 63 80) collect (loop for n in (list 0 7 -1 -100 most-negative-fixnum most-positive-fixnum (1+ (ash 1 79)) (- (ash 1 90))) collect (extract-low width n)))
(defun extract-order (w x) (let (steps) (list (handler-case (ldb (byte (progn (push 1 steps) w) 0) (progn (push 2 steps) x)) (type-error () :type)) steps)))
(list (extract-order 3 -1) (extract-order 70 -1) (extract-order 0 :bad) (extract-order 4 :bad))
;;; SBCL delays an invalid BYTE width error until LDB. EGCL signals
;;; from BYTE itself, before evaluation of the integer operand.
(loop for w in '(-1 :bad) collect (let ((result (extract-order w 10))) #+egcl (assert (equal (second result) '(1))) (first result)))
(loop for i below 100000 sum (extract-low (logand i 7) i))
