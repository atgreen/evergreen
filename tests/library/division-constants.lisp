;;; Division by a constant compiles to a multiply or a shift. Compare
;;; each compiled form with a divisor that the compiler cannot see, at
;;; quotient boundaries and at both ends of the fixnum range.
(defparameter *divisors* '(2 3 4 5 6 7 8 9 10 11 12 13 25 60 64 100 127 128 129 255 256 1000 1024 3600 65535 65536 86400 1000000 536870912 999999937 1000000000 1073741822 1073741823 1073741824 4294967296 -1 -2 -3 -10 1))
(defparameter *lo* (- (expt 2 62)))
(defparameter *hi* (1- (expt 2 62)))
(defun dividends (d) (let ((r nil) (m (abs d))) (dolist (e '(-1 0 1)) (dolist (k '(-3 -2 -1 0 1 2 3 1000 -1000 123456789 -123456789)) (push (+ (* k m) e) r)) (dotimes (k 3) (push (+ (* m (- (floor *hi* m) k)) e) r) (push (+ (* m (+ (ceiling *lo* m) k)) e) r)) (push (+ *hi* e) r) (push (+ *lo* e) r)) (list* 5/2 -7/3 2.5d0 -9.75d0 (expt 10 30) (- (expt 10 30)) r)))
(defun quotients (d) (compile nil `(lambda (x) (list (truncate x ,d) (rem x ,d) (floor x ,d) (mod x ,d) (multiple-value-list (truncate x ,d)) (multiple-value-list (floor x ,d))))))
(defun reference (x d) (declare (notinline truncate rem floor mod)) (list (truncate x d) (rem x d) (floor x d) (mod x d) (multiple-value-list (truncate x d)) (multiple-value-list (floor x d))))
(defun check-divisor (d) (let ((f (quotients d))) (loop for x in (dividends d) unless (equal (funcall f x) (reference x d)) collect (list x d))))
(mapcan #'check-divisor *divisors*)
;;; Hot loops reach the optimizing tier with signed, unsigned and
;;; unknown dividends, spilled inputs and live neighbours.
(defun digits (n) (let ((r nil)) (loop (multiple-value-bind (q d) (truncate n 10) (push d r) (when (= q 0) (return r)) (setq n q)))))
(digits 9081726354)
(defun digit-sum (n) (let ((s 0)) (loop while (> n 0) do (incf s (rem n 10)) (setq n (floor n 10))) s))
(defun mixed (a b c d e f g h) (list (floor a 7) (mod b 7) (truncate c 7) (rem d 7) (floor e 1000) (mod f 1000) (truncate g 1000) (rem h 16) a b c d e f g h))
(defun signed-loop (n) (let ((s 0)) (loop for i from (- n) to n do (setq s (logxor (+ s (floor i 7)) (mod i 10) (truncate i 12) (rem i 100) (truncate i 16) (rem i 64)))) s))
(defun unsigned-loop (n) (let ((s 0)) (dotimes (i n s) (setq s (logxor (+ s (floor i 7)) (mod i 10) (truncate i 12) (rem i 100) (truncate i 16) (rem i 64))))))
(defun wide-loop (x n) (let ((s 0)) (dotimes (i n s) (setq s (logxor s (floor (- x i) 1000003) (rem (+ i (- x)) 97) (mod (- x i) 97))))))
(let ((last nil)) (dotimes (i 200 last) (setq last (list (signed-loop 500) (unsigned-loop 1000) (wide-loop 4611686018427387903 500) (wide-loop -4611686018427386000 500) (digit-sum (* i 987654321)) (digits (- i)) (mixed (- i) (- i) (- i) (- i) i i i i)))))
(sleep 1)
(let ((last nil)) (dotimes (i 200 last) (setq last (list (signed-loop 500) (unsigned-loop 1000) (wide-loop 4611686018427387903 500) (wide-loop -4611686018427386000 500) (digit-sum (* i 987654321)) (digits (- i)) (mixed (- i) (- i) (- i) (- i) i i i i)))))
(mixed (expt 2 70) (- (expt 2 70)) (expt 2 70) (- (expt 2 70)) 7/2 7/2 -7/2 -7/2)
;;; Evaluation order, a single evaluation, and errors that name the operand.
(let ((n 0)) (list (multiple-value-list (floor (incf n 17) 5)) n))
(handler-case (funcall (compile nil '(lambda (x) (floor x 10))) 'a) (type-error (c) (type-error-datum c)))
(let ((f (lambda (x) (declare (notinline floor)) (floor x 10)))) (funcall f -1))
(multiple-value-list (funcall #'truncate -17 5))
