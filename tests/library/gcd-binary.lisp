;;; Fixnum GCD runs Stein's algorithm in the runtime. Cover signs, zeros,
;;; powers of two, MOST-NEGATIVE-FIXNUM (whose GCD can be a bignum) and
;;; mixed fixnum and bignum arguments.
(list (gcd) (gcd 0) (gcd -7) (gcd 0 0) (gcd 0 -12) (gcd -12 0) (gcd 12 18) (gcd -12 18) (gcd 12 -18) (gcd -12 -18))
(list (gcd 1 most-positive-fixnum) (gcd most-positive-fixnum most-positive-fixnum) (gcd (expt 2 61) (expt 2 40)) (gcd (* 3 (expt 2 50)) (* 9 (expt 2 20))))
(list (gcd most-negative-fixnum most-negative-fixnum) (gcd most-negative-fixnum 0) (gcd most-negative-fixnum 6) (gcd most-negative-fixnum (expt 2 61)) (gcd most-negative-fixnum most-positive-fixnum))
(list (gcd (expt 2 64) 48) (gcd 48 (expt 2 64)) (gcd (* 7 (expt 10 30)) 35) (gcd 12 18 -27) (gcd 4611686018427387903 3074457345618258602))
(let ((r 0)) (dotimes (i 2000 r) (setq r (logxor r (gcd (* i 2654435761) (* (+ i 1) 40503) ) (* 7 (gcd (- (* i i i)) (* 6 (+ i 5))))))))
(let ((bad nil)) (dotimes (i 300 bad) (let* ((a (- (* i 9973 104729) 1500000000)) (b (- (* i i 7919) 50000))) (unless (and (= (mod a (max 1 (gcd a b))) 0) (= (mod b (max 1 (gcd a b))) 0) (= (gcd a b) (gcd b a)) (>= (gcd a b) 0)) (push (list a b) bad)))))
(handler-case (gcd 1/2 3) (type-error () :type-error))
