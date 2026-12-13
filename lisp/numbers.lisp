;;; Read in both the bootstrap compiler and the target numeric library.
;;; Keep all intermediate differences within the signed target fixnum range.
(defun %plusp (n)
  (%require (typep n 'fixnum))
  (typep n '(integer 1 4611686018427387903)))

;;; Subtractive lagged Fibonacci with lags 55 and 24 modulo 2^62.
;;; The cursor follows the 55 history words. No object addresses or host
;;; random state enter the reproducible initial stream.
(defun %draw (state)
  (let* ((i (aref state 55)) (j (+ i 31))
         (k (if (typep j '(integer 55 85)) (- j 55) j))
         (word (logand (- (aref state i) (aref state k)) 4611686018427387903)))
    (setf (aref state i) word)
    (setf (aref state 55) (if (eq i 54) 0 (+ i 1)))
    word))

(defun %initial-state ()
  (let ((state (make-array 56 :initial-element 0))
        (index 0) (a 3141592653589793238) (b 1))
    (dotimes (i 55)
      (setf (aref state index) a)
      (let ((next (logand (- a b) 4611686018427387903)))
        (setf a b)
        (setf b next))
      (setf index (+ index 21))
      (when (typep index '(integer 55 75)) (setf index (- index 55))))
    (dotimes (i 220) (%draw state))
    state))

(defun %bounded-random (limit state)
  (%require (%plusp limit))
  ;; Reject the unused high end of the next power of two to avoid bias.
  (let ((mask 0) (top (- limit 1)) (value limit))
    (loop while (%plusp (- top mask)) do (setf mask (+ (+ mask mask) 1)))
    (loop while (not (%plusp (- limit value))) do
      (setf value (logand mask (%draw state))))
    value))

(declaim (special *generator*))
(defun %random (limit)
  (unless *generator* (setf *generator* (%initial-state)))
  (%bounded-random limit *generator*))
