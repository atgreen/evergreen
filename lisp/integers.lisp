;;; Integer and rational functions for the target number library.
;;; Fixnum arguments are complete. A ratio argument is reduced to an
;;; integer division of cross products. Floats wait for float lowering.

(defun %numberp (x) (typep x '(or fixnum ratio single-float double-float complex)))
(defun %realp (x) (typep x '(or fixnum ratio single-float double-float)))
(defun %rationalp (x) (typep x '(or fixnum ratio)))
(defun %floatp (x) (typep x '(or single-float double-float)))

;;; Truncating division of fixnums. %DIVISION keeps the quotient
;;; magnitude negative and the remainder nonpositive.
(defun %truncate-integers (x y)
  (multiple-value-bind (q r) (%division x y)
    (values (if (eq (%less x 0) (%less y 0)) (- 0 q) q)
            (if (%plusp x) (- 0 r) r))))

;;; Divide X by Y and return the truncated quotient and the remainder.
(defun %truncate-rationals (x y)
  (if (and (typep x 'fixnum) (typep y 'fixnum))
      (%truncate-integers x y)
      (let ((q (%truncate-integers (* (%rational-numerator x) (%rational-denominator y))
                                   (* (%rational-denominator x) (%rational-numerator y)))))
        (values q (- x (* q y))))))

(defun %truncate (x &optional (y 1))
  (%truncate-rationals x y))

(defun %rem (x y)
  (multiple-value-bind (q r) (%truncate-rationals x y)
    (declare (ignore q))
    r))

(defun %floor (x &optional (y 1))
  (multiple-value-bind (q r) (%truncate-rationals x y)
    (if (and (not (eql r 0)) (not (eq (%minusp r) (%minusp y))))
        (values (- q 1) (+ r y))
        (values q r))))

;;; Ties go to the even quotient.
(defun %round (x &optional (y 1))
  (multiple-value-bind (q r) (%truncate-rationals x y)
    (if (eql r 0)
        (values q r)
        (let* ((half (%abs r)) (rest (- (%abs y) half))
               (away (if (eql half rest) (eq (logand q 1) 1) (%less rest half))))
          (cond ((not away) (values q r))
                ((eq (%minusp x) (%minusp y)) (values (+ q 1) (- r y)))
                (t (values (- q 1) (+ r y))))))))

(defun %signum (x)
  (cond ((%complexp x) (%rational-divide x (%abs x)))
        ((eql x 0) 0)
        ((%minusp x) -1)
        (t 1)))

(defun %conjugate (x)
  (if (%complexp x) (%complex (%realpart x) (- 0 (%imagpart x))) x))

(defun %rationalize (x) (%require (%rationalp x)) x)

(defun %isqrt (n)
  (%require (and (typep n 'fixnum) (not (%less n 0))))
  (if (%less n 2)
      n
      ;; Newton's method from an overestimate decreases monotonically.
      (let ((x (%ash 1 (%ash-right (+ (%integer-length n) 1) 1))))
        (loop while t do
          (let ((next (%ash-right (+ x (%truncate-integers n x)) 1)))
            (unless (%less next x) (return-from %isqrt x))
            (setf x next))))))

(defun %lcm (&rest integers)
  (let ((result 1))
    (dolist (n integers)
      (%require (typep n 'fixnum))
      (setf result (if (or (eq n 0) (eq result 0))
                       0
                       (%abs (* (%truncate-integers result (%gcd result n)) n)))))
    result))

(defun %logcount (n)
  (%require (typep n 'fixnum))
  (let ((x (if (%less n 0) (%lognot n) n)) (count 0))
    (loop while (not (eq x 0)) do
      (setf count (+ count (logand x 1)))
      (setf x (%ash-right x 1)))
    count))

(defun %logeqv (&rest integers)
  (let ((result -1))
    (dolist (x integers) (setf result (%lognot (%logxor result x))))
    result))
(defun %lognand (a b) (%lognot (logand a b)))
(defun %lognor (a b) (%lognot (%logior a b)))
(defun %logandc1 (a b) (logand (%lognot a) b))
(defun %logorc1 (a b) (%logior (%lognot a) b))
(defun %logorc2 (a b) (%logior a (%lognot b)))
(defun %logtest (a b) (not (eq (logand a b) 0)))

;;; Byte specifiers are (SIZE . POSITION) conses.
(defun %byte-size (spec) (car spec))
(defun %byte-position (spec) (cdr spec))

(defun %byte-mask (spec)
  (%ash (- (%ash 1 (car spec)) 1) (cdr spec)))

(defun %mask-field (spec n) (logand n (%byte-mask spec)))
(defun %ldb-test (spec n) (not (eq (%mask-field spec n) 0)))

(defun %deposit-field (new spec n)
  (let ((mask (%byte-mask spec)))
    (%logior (logand n (%lognot mask)) (logand new mask))))

(defun %dpb (new spec n)
  (%deposit-field (%ash new (cdr spec)) spec n))

;;; BOOLE operation codes match SBCL's BOOLE-CLR .. BOOLE-XOR values.
(defun %boole (op a b)
  (cond ((eq op 0) 0)
        ((eq op 1) -1)
        ((eq op 2) a)
        ((eq op 3) b)
        ((eq op 4) (%lognot a))
        ((eq op 5) (%lognot b))
        ((eq op 6) (logand a b))
        ((eq op 7) (%logior a b))
        ((eq op 8) (%logxor a b))
        ((eq op 9) (%logeqv a b))
        ((eq op 10) (%lognand a b))
        ((eq op 11) (%lognor a b))
        ((eq op 12) (%logandc1 a b))
        ((eq op 13) (%logandc2 a b))
        ((eq op 14) (%logorc1 a b))
        ((eq op 15) (%logorc2 a b))
        (t (error 'type-error :datum op :expected-type '(integer 0 15)))))

(defun %float-radix (x) (%require (%floatp x)) 2)
