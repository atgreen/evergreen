;;; A remainder by a literal compared with zero becomes a divisibility
;;; test on x86-64. Compare every form with the called functions.
(defparameter *values* (let ((r (list 0 1 -1 2 -2 most-positive-fixnum most-negative-fixnum (1+ most-negative-fixnum) (1- most-positive-fixnum)))) (dolist (d '(3 5 6 7 10 12 24 100 1000 999999937 1073741823 1073741822 805306368) r) (dolist (k (list 1 -1 (floor most-positive-fixnum d) (- (floor most-positive-fixnum d)) 12345)) (dolist (e '(-1 0 1)) (push (+ (* k d) e) r))))))
(defun inline-tests (x) (list (zerop (mod x 3)) (zerop (rem x 7)) (= (mod x 10) 0) (= 0 (rem x 12)) (/= (mod x 100) 0) (/= 0 (rem x 1000)) (zerop (mod x 999999937)) (zerop (rem x 1073741823)) (zerop (mod x 1073741822)) (zerop (rem x 805306368)) (zerop (mod x 24)) (if (zerop (rem x 6)) :six :other)))
(defun called-tests (x) (declare (notinline zerop = /= mod rem)) (list (zerop (mod x 3)) (zerop (rem x 7)) (= (mod x 10) 0) (= 0 (rem x 12)) (/= (mod x 100) 0) (/= 0 (rem x 1000)) (zerop (mod x 999999937)) (zerop (rem x 1073741823)) (zerop (mod x 1073741822)) (zerop (rem x 805306368)) (zerop (mod x 24)) (if (zerop (rem x 6)) :six :other)))
(defun mismatches () (loop for x in *values* unless (equal (inline-tests x) (called-tests x)) collect x))
(mismatches)
(length *values*)
;;; Hot loops reach T2.
(defun fizz (n) (let ((s 0)) (dotimes (i n s) (setq s (+ s (cond ((zerop (mod i 15)) 15) ((zerop (mod i 5)) 5) ((zerop (mod i 3)) 3) (t 0)))))))
(defun signed-count (n) (let ((c 0)) (loop for i from (- n) to n do (when (= 0 (rem i 7)) (incf c)) (when (/= (mod i 9) 0) (incf c))) c))
(defun warm () (let (last) (dotimes (i 300 last) (setq last (list (fizz 2000) (signed-count 1000) (mismatches))))))
(warm)
(sleep 1)
(warm)
(sleep 1)
(warm)
;;; Other numbers take the general path, with its errors.
(list (zerop (mod (expt 10 30) 3)) (zerop (mod (1+ (expt 10 30)) 3)) (zerop (rem (- (expt 2 70)) 6)) (= (mod 7.5 3) 0) (zerop (mod 9.0 3)) (zerop (mod 9/2 3)) (zerop (rem -21 7)))
(handler-case (zerop (mod "x" 3)) (type-error () :type-error))
(let ((log nil)) (list (zerop (mod (progn (push 1 log) 21) 7)) (= (progn (push 2 log) 0) (rem (progn (push 3 log) 22) 7)) log))
