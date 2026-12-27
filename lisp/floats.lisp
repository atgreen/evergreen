;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Float decomposition, conversion and rounding for the target number
;;; library. Arithmetic and contagion are native. Everything here reads
;;; or builds IEEE bit patterns through the EGCL-PRIM accessors.

(defun %double-p (x) (typep x 'double-float))

(defun %check-float (x)
  (unless (floatp x) (error 'type-error :datum x :expected-type 'float)))

;;; MANTISSA, EXPONENT and NEGATIVE such that |X| = MANTISSA * 2^EXPONENT.
;;; Zero has a zero mantissa. Infinities and NaNs have no decomposition.
(defun %float-parts (x)
  (%check-float x)
  (multiple-value-bind (field fraction negative hidden bias)
      (if (%double-p x)
          (let ((hi (egcl-prim:double-high x)))
            (values (ldb (byte 11 20) hi)
                    (logior (ash (ldb (byte 20 0) hi) 32) (egcl-prim:double-low x))
                    (logbitp 31 hi) 4503599627370496 1075))
          (let ((bits (egcl-prim:single-bits x)))
            (values (ldb (byte 8 23) bits) (ldb (byte 23 0) bits)
                    (logbitp 31 bits) 8388608 150)))
    (when (eql field (if (%double-p x) 2047 255))
      (error "~S is an infinity or NaN" x))
    (if (eql field 0)
        (values fraction (- 1 bias) negative)
        (values (+ hidden fraction) (- field bias) negative))))

(defun %integer-decode-float (x)
  (multiple-value-bind (mantissa exponent negative) (%float-parts x)
    (if (eql mantissa 0)
        (values 0 0 (if negative -1 1))
        (values mantissa exponent (if negative -1 1)))))

(defun %float-digits (x) (%check-float x) (if (%double-p x) 53 24))

(defun %float-precision (x)
  (multiple-value-bind (mantissa) (%float-parts x)
    (min (integer-length mantissa) (%float-digits x))))

;;; 2^N as a double, built directly while N is a normal exponent.
(defun %double-power-of-two (n)
  (egcl-prim:words-double 0 (ash (+ n 1023) 20)))

;;; Multiplying by a power of two is exact until the result overflows
;;; or becomes denormal. Large shifts go in normal-sized steps.
(defun %scale-float (x n)
  (%check-float x)
  (unless (integerp n) (error 'type-error :datum n :expected-type 'integer))
  (let ((result (if (%double-p x) x (%single-to-double x))))
    (loop while (> n 1000) do (setf result (* result (%double-power-of-two 1000)) n (- n 1000)))
    (loop while (< n -1000) do (setf result (* result (%double-power-of-two -1000)) n (+ n 1000)))
    (setf result (* result (%double-power-of-two n)))
    (if (%double-p x) result (%double-to-single result))))

(defun %float-sign (x &optional (y (if (%double-p x) 1d0 1.0)))
  (%check-float x)
  (%check-float y)
  (let ((magnitude (abs y))
        (negative (logbitp 31 (if (%double-p x) (egcl-prim:double-high x) (egcl-prim:single-bits x)))))
    (if negative (- magnitude) magnitude)))

(defun %decode-float (x)
  (multiple-value-bind (mantissa exponent negative) (%float-parts x)
    (let ((one (if (%double-p x) 1d0 1.0)))
      (if (eql mantissa 0)
          (values (if (%double-p x) 0d0 0.0) 0 (if negative (- one) one))
          (let ((n (integer-length mantissa)))
            (values (%scale-float (%float-of-integer mantissa x) (- n))
                    (+ exponent n)
                    (if negative (- one) one)))))))

;;; Round MANTISSA * 2^-SHIFT to an integer, ties to even.
(defun %round-shift (mantissa shift)
  (if (<= shift 0)
      (ash mantissa (- shift))
      (let* ((q (ash mantissa (- shift)))
             (r (- mantissa (ash q shift)))
             (half (ash 1 (- shift 1))))
        (if (or (> r half) (and (eql r half) (oddp q))) (+ q 1) q))))

(defun %single-to-double (x)
  (multiple-value-bind (mantissa exponent negative) (%float-parts x)
    (let ((magnitude (* (* 1d0 mantissa) (%double-power-of-two exponent))))
      (if negative (- magnitude) magnitude))))

;;; Round a double to the nearest single, ties to even, including
;;; denormal results. A result past the largest single overflows.
(defun %double-to-single (x)
  (multiple-value-bind (mantissa exponent negative) (%float-parts x)
    (let ((sign (if negative #x80000000 0)))
      (if (eql mantissa 0)
          (egcl-prim:bits-single sign)
          (let* ((n (integer-length mantissa))
                 (biased (+ exponent n 126)))
            (if (>= biased 1)
                (let ((m (%round-shift mantissa (- n 24))))
                  (when (eql m 16777216) (setf m 8388608 biased (+ biased 1)))
                  (when (>= biased 255)
                    (error "Floating-point overflow converting ~S to SINGLE-FLOAT" x))
                  (egcl-prim:bits-single (logior sign (ash biased 23) (- m 8388608))))
                ;; A denormal counts units of 2^-149. Rounding up to 2^23
                ;; yields the smallest normal through the same bits.
                (egcl-prim:bits-single
                 (logior sign (%round-shift mantissa (- -149 exponent))))))))))

;;; An integer in the format of PROTOTYPE. Native conversion rounds.
(defun %float-of-integer (n prototype)
  ;; Going through double can round a large integer onto a single
  ;; midpoint. Let the runtime round once in the requested format.
  (if (%double-p prototype)
      (* 1d0 n)
      (let ((x (* 1.0 n)))
        (when (and (not (typep n 'fixnum))
                   (eql (ldb (byte 8 23) (egcl-prim:single-bits x)) 255))
          (error "Floating-point overflow converting ~S to SINGLE-FLOAT" n))
        x)))

(defun %float (x &optional (prototype nil prototype-p))
  (when prototype-p (%check-float prototype))
  (cond ((floatp x)
         (cond ((not prototype-p) x)
               ((eq (%double-p x) (%double-p prototype)) x)
               ((%double-p prototype) (%single-to-double x))
               (t (%double-to-single x))))
        ((integerp x) (%float-of-integer x (if prototype-p prototype 1.0)))
        ;; The runtime rounds the exact ratio once in the target format.
        ((typep x 'ratio)
         (if (and prototype-p (%double-p prototype)) (* 1d0 x) (* 1.0 x)))
        (t (error 'type-error :datum x :expected-type 'real))))

;;; The exact rational value. Strip low zero bits first so the
;;; denominator stays as small as possible.
(defun %rational (x)
  (cond ((rationalp x) x)
        ((floatp x)
         (multiple-value-bind (mantissa exponent negative) (%float-parts x)
           (loop while (and (< exponent 0) (> mantissa 0) (evenp mantissa))
                 do (setf mantissa (ash mantissa -1) exponent (+ exponent 1)))
           (let ((magnitude (if (>= exponent 0) (ash mantissa exponent)
                                (/ mantissa (ash 1 (- exponent))))))
             (if negative (- magnitude) magnitude))))
        (t (error 'type-error :datum x :expected-type 'real))))

;;; Find the simplest fraction in the interval whose endpoints are
;;; lo/ld and hi/hd. An integer in the interval ends the continued
;;; fraction. Otherwise remove the common integer part and invert,
;;; exchanging the endpoints. An open upper endpoint with hd=0 is +inf.
(defun %simplest-fraction (lo ld hi hd closed)
  (let ((p0 0) (q0 1) (p1 1) (q1 0))
    (loop
      (multiple-value-bind (a remainder) (floor lo ld)
        (let* ((k (if (and closed (zerop remainder)) a (1+ a)))
               (top (* k hd)))
          (when (or (< top hi) (and closed (= top hi)))
            (return (/ (+ (* k p1) p0) (+ (* k q1) q0)))))
        (psetf p0 p1 p1 (+ (* a p1) p0) q0 q1 q1 (+ (* a q1) q0)
               lo hd ld (- hi (* a hd)) hi ld hd remainder)))))

(defun %rationalize (x)
  (when (rationalp x) (return-from %rationalize x))
  (unless (floatp x) (error 'type-error :datum x :expected-type 'real))
  (multiple-value-bind (m e negative) (%float-parts x)
    (when (or (zerop m) (>= e 0)) (return-from %rationalize (%rational x)))
    ;; Endpoints in quarter ulps. At a normal power of two the gap
    ;; below is half as wide, except at the smallest normal. Ties round
    ;; to this value exactly when its last significand bit is even.
    (let* ((n (* 4 m)) (d (ash 1 (- 2 e)))
           (narrow (and (> e (if (%double-p x) -1074 -149))
                        (= m (ash 1 (1- (%float-digits x))))))
           (value (%simplest-fraction (- n (if narrow 1 2)) d (+ n 2) d (evenp m))))
      (if negative (- value) value))))

;;; The integer part of a float, toward zero.
(defun %float-truncate-integer (f)
  (or (%integer-operation 14 f 0)
      (multiple-value-bind (mantissa exponent negative) (%float-parts f)
        (let ((magnitude (ash mantissa exponent)))
          (if negative (- magnitude) magnitude)))))

(defun %truncate-floats (x y operation)
  (%check-division operation x y)
  (let ((q (%float-truncate-integer (/ x y))))
    (values q (- x (* q y)))))

;;; The float quotient of each rounding operator. The format follows
;;; contagion, and rationals give single floats.
(defun %float-quotient (q x y)
  (%float q (if (or (%double-p x) (%double-p y)) 1d0 1.0)))

(defun %ffloor (x &optional (y 1))
  (multiple-value-bind (q r) (floor x y) (values (%float-quotient q x y) r)))
(defun %fceiling (x &optional (y 1))
  (multiple-value-bind (q r) (ceiling x y) (values (%float-quotient q x y) r)))
(defun %ftruncate (x &optional (y 1))
  (multiple-value-bind (q r) (truncate x y) (values (%float-quotient q x y) r)))
(defun %fround (x &optional (y 1))
  (multiple-value-bind (q r) (round x y) (values (%float-quotient q x y) r)))

;;; Transcendental functions. Each computes in double precision. Single
;;; and rational arguments give single results, rounded once at the end.
;;; Constants are bit patterns, because float literals cannot yet live
;;; in the cold image.
(defun %bits-double (high low) (egcl-prim:words-double low high))

(defun %ln2-hi () (%bits-double #x3FE62E42 #xFEE00000))
(defun %ln2-lo () (%bits-double #x3DEA39EF #x35793C76))
(defun %pi-double () (%bits-double #x400921FB #x54442D18))
(defun %half-pi () (%bits-double #x3FF921FB #x54442D18))
(defun %quarter-pi () (%bits-double #x3FE921FB #x54442D18))
(defun %pio2-1 () (%bits-double #x3FF921FB #x54400000))
(defun %pio2-1t () (%bits-double #x3DD0B461 #x1A626331))

(defun %real-double (x)
  (cond ((typep x 'double-float) x)
        ((realp x) (%float x 1d0))
        (t (error 'type-error :datum x :expected-type 'real))))

;;; Apply a double function to X and return the result in X's format.
(defun %in-format (x value)
  (if (typep x 'double-float) value (%double-to-single value)))

;;; Sum INIT and each later term from NEXT, which sees the previous
;;; TERM and the index K. Stop once a term no longer changes INIT, then
;;; add the terms smallest first to limit rounding error.
(defmacro %series ((term init) next)
  `(let* ((first ,init) (,term first) (k 1) (terms nil))
     (loop
       (setf ,term ,next k (+ k 1))
       (when (= (+ first ,term) first) (return))
       (push ,term terms))
     ;; With no correction, adding +0 would lose an initial negative zero.
     (if terms
         (let ((sum 0d0))
           (dolist (v terms) (setf sum (+ sum v)))
           (+ first sum))
         first)))

;;; Veltkamp splitting and Dekker's exact product: A*B = P + ERR.
(defun %two-product (a b)
  (flet ((split (v)
           (let* ((c (* 134217729d0 v)) (hi (- c (- c v))))
             (values hi (- v hi)))))
    (multiple-value-bind (ahi alo) (split a)
      (multiple-value-bind (bhi blo) (split b)
        (let ((p (* a b)))
          (values p (+ (+ (+ (- (* ahi bhi) p) (* ahi blo)) (* alo bhi)) (* alo blo))))))))

(defun %sqrt-double (x)
  ;; Callers supply a nonnegative double. Keep the diagnostic from
  ;; %FLOAT-PARTS for infinities and NaNs.
  (or (egcl-prim:try-float-sqrt x)
      (error "~S is an infinity or NaN" x)))

;;; sqrt(X^2 + Y^2) without intermediate overflow or underflow. Scale
;;; the larger magnitude near 1, form both squares exactly with
;;; %TWO-PRODUCT, and correct the root from the exact residual.
(defun %hypot-double (x y)
  (let ((a (abs x)) (b (abs y)))
    (when (< a b) (rotatef a b))
    (cond ((zerop a) a)
          ((not (%finite-nonzero-float-p a)) a)
          ((zerop b) a)
          (t
           (multiple-value-bind (mantissa exponent) (%float-parts a)
             (let* ((k (+ exponent (integer-length mantissa)))
                    (sa (%scale-float a (- k)))
                    (sb (%scale-float b (- k))))
               (multiple-value-bind (pa ea) (%two-product sa sa)
                 (multiple-value-bind (pb eb) (%two-product sb sb)
                   (let* ((high (+ pa pb))
                          (low (+ (- pb (- high pa)) (+ ea eb)))
                          (root (%sqrt-double high)))
                     (multiple-value-bind (pr er) (%two-product root root)
                       (%scale-float
                        (+ root (/ (+ (- (- high pr) er) low) (* 2d0 root)))
                        k)))))))))))

(defun %complex-in-format (proto re im)
  (complex (%in-format proto re) (%in-format proto im)))

(defun %complex-sqrt (z)
  ;; Compute the larger component first, then use 2uv = Im(z).
  ;; Scale before forming the norm so even the largest finite inputs
  ;; have finite roots. Preserve the side of the cut at signed zero.
  (let* ((proto (realpart z))
         (x (%real-double proto)) (y (%real-double (imagpart z)))
         (a (abs x)) (b (abs y)) (scale (max a b)))
    (if (zerop scale)
        (%complex-in-format proto 0d0 y)
        (let* ((u (/ a scale)) (v (/ b scale))
               (large (* (%sqrt-double scale)
                         (%sqrt-double (* 0.5d0 (+ u (%hypot-double u v)))))))
          (if (minusp x)
              (%complex-in-format proto (/ b (* 2d0 large)) (%float-sign y large))
              (%complex-in-format proto large (/ y (* 2d0 large))))))))

(defun %sqrt (x)
  (cond ((egcl-prim:try-float-sqrt x))
        ((complexp x) (%complex-sqrt x))
        ((minusp x)
         (let ((root (%in-format (if (floatp x) x 1.0) (%sqrt-double (- (%real-double x))))))
           (complex (* root 0) root)))
        (t (%in-format (if (floatp x) x 1.0) (%sqrt-double (%real-double x))))))

(defun %exp-double (x)
  (cond ((> x 709.782712893384d0)
         (error "Floating-point overflow in EXP of ~S" x))
        ((< x -745.1332191019412d0) 0d0)
        (t
         (let* ((k (%float-truncate-integer (+ (* x 1.4426950408889634d0) (if (minusp x) -0.5d0 0.5d0))))
                (r (- (- x (* k (%ln2-hi))) (* k (%ln2-lo))))
                (sum (%series (term 1d0) (/ (* term r) k))))
           (%scale-float sum k)))))

(defun %check-power-underflow (value base power)
  ;; Callers have excluded an exact zero. Preserve subnormals. With the
  ;; :UNDERFLOW trap enabled, signal and make the correctly signed rounded
  ;; result available through CONTINUE; masked, as by default, return it.
  (when (and (zerop value) (not (zerop (logand (egcl-prim:float-control) 16))))
    (cerror "Use the rounded zero." 'floating-point-underflow
            :operation (if power 'expt 'exp)
            :operands (if power (list base power) (list base))))
  value)

(defun %exp-overflow (proto factor base power)
  (unless (zerop (logand (egcl-prim:float-control) 8))
    (error 'floating-point-overflow :operation (if power 'expt 'exp)
           :operands (if power (list base power) (list base))))
  (%float-sign factor (if (%double-p proto) (%bits-double #x7ff00000 0)
                          (egcl-prim:bits-single #x7f800000))))

(defun %exponential (proto x angle base power)
  ;; Share exp(x) between the components. If the magnitude itself
  ;; overflows, include the component's factor in the exponent instead.
  (let ((magnitude (and (<= x 709.782712893384d0) (%exp-double x))))
    (flet ((component (factor)
             (let ((value
                     (cond (magnitude (* factor magnitude))
                           ((zerop factor) factor)
                           (t (let ((reduced (+ x (%log-double (abs factor)))))
                                (when (> reduced 709.782712893384d0)
                                  (return-from component (%exp-overflow proto factor base power)))
                                (%float-sign factor (%exp-double reduced)))))))
               ;; The midpoint between the largest finite single and 2^128.
               (if (and (not (%double-p proto)) (>= (abs value) 3.4028235677973366d38))
                   (%exp-overflow proto factor base power)
                   (%in-format proto value)))))
      (%check-power-underflow
       (if angle
           (complex (component (%cos-double angle)) (component (%sin-double angle)))
           (component 1d0))
       base power))))

(defun %exp (x)
  (%exponential (realpart x) (%real-double (realpart x))
                (and (complexp x) (%real-double (imagpart x))) x nil))

;;; 2 atanh S = log ((1 + S) / (1 - S)) for small S.
(defun %atanh-series (s)
  (let ((s2 (* s s)) (power s))
    (* 2d0 (%series (term s) (progn (setf power (* power s2)) (/ power (+ (* 2 k) 1)))))))

(defun %log-double (x)
  (multiple-value-bind (mantissa exponent) (%float-parts x)
    (let* ((n (integer-length mantissa))
           (e (+ exponent n -1))
           (f (%scale-float x (- e))))
      ;; Keep F in [sqrt(1/2), sqrt(2)) so the series converges fast.
      (when (> f 1.4142135623730951d0) (setf f (* f 0.5d0) e (+ e 1)))
      (+ (* e (%ln2-hi)) (+ (%atanh-series (/ (- f 1d0) (+ f 1d0))) (* e (%ln2-lo)))))))

;;; log(1 + U) without cancellation when U is small.
(defun %log1p-double (u)
  (if (< (abs u) 0.5d0)
      (%atanh-series (/ u (+ 2d0 u)))
      (%log-double (+ 1d0 u))))

(defun %log-magnitude (x y)
  ;; Compute log(hypot(x,y)) without squaring large or tiny components.
  (let ((a (abs x)) (b (abs y)))
    (when (< a b) (rotatef a b))
    (let ((ratio (/ b a)))
      (+ (%log-double a) (* 0.5d0 (%log1p-double (* ratio ratio)))))))

(defun %log (x &optional (base nil base-p))
  ;; With a base, a double in either argument makes both logs double.
  (when base-p
    (if (and (realp x) (realp base) (plusp x) (plusp base))
        (return-from %log
          (%in-format (if (or (typep x 'double-float) (typep base 'double-float)) 1d0 1.0)
                      (/ (%log-double (%real-double x)) (%log-double (%real-double base)))))
        (return-from %log (/ (%log x) (%log base)))))
  (cond ((zerop x) (error 'division-by-zero :operation 'log :operands (list x)))
        ((complexp x)
         (let ((a (%real-double (realpart x))) (b (%real-double (imagpart x))))
           (%complex-in-format (realpart x) (%log-magnitude a b) (%atan2-double b a))))
        ((minusp x)
         (let ((proto (if (floatp x) x 1.0)))
           (complex (%in-format proto (%log-double (- (%real-double x))))
                    (%in-format proto (%pi-double)))))
        (t (%in-format (if (floatp x) x 1.0) (%log-double (%real-double x))))))

;;; Reduce X by multiples of pi/2. Return R in [-pi/4, pi/4] and the
;;; quadrant K mod 4.
(defun %reduce-half-pi (x)
  (when (> (abs x) 1d15) (error "~S is too large for trigonometric reduction" x))
  (let* ((k (%float-truncate-integer (+ (* x 0.6366197723675814d0) (if (minusp x) -0.5d0 0.5d0))))
         (r (- (- x (* k (%pio2-1))) (* k (%pio2-1t)))))
    (values r (logand k 3))))

(defun %sin-kernel (r)
  (let ((r2 (* r r)))
    (%series (term r) (/ (* (- term) r2) (* (* 2 k) (+ (* 2 k) 1))))))

(defun %cos-kernel (r)
  (let ((r2 (* r r)))
    (%series (term 1d0) (/ (* (- term) r2) (* (- (* 2 k) 1) (* 2 k))))))

(defun %sin-double (x)
  (multiple-value-bind (r q) (%reduce-half-pi x)
    (case q (0 (%sin-kernel r)) (1 (%cos-kernel r)) (2 (- (%sin-kernel r))) (t (- (%cos-kernel r))))))

(defun %cos-double (x)
  (multiple-value-bind (r q) (%reduce-half-pi x)
    (case q (0 (%cos-kernel r)) (1 (- (%sin-kernel r))) (2 (- (%cos-kernel r))) (t (%sin-kernel r)))))

(defun %tan-double (x)
  (multiple-value-bind (r q) (%reduce-half-pi x)
    (let ((s (%sin-kernel r)) (c (%cos-kernel r)))
      (if (evenp q) (/ s c) (- (/ c s))))))

(defun %complex-tan-parts (x y)
  ;; Separate the circular and hyperbolic arguments. Near a pole the
  ;; sum of squares avoids subtracting nearly equal cosines. For large
  ;; |y| divide both parts by exp(2|y|) before evaluating the ratio.
  (let ((s (%sin-double x)) (c (%cos-double x)) (a (abs y)))
    (if (> a 20d0)
        (let* ((u (if (> a 375d0) 0d0 (%exp-double (* -2d0 a))))
               (den (+ 1d0 (* 2d0 u (- (* c c) (* s s))) (* u u))))
          (values (/ (* 4d0 u s c) den) (%float-sign y (/ (- 1d0 (* u u)) den))))
        (let* ((sh (%sinh-double y)) (den (+ (* c c) (* sh sh))))
          (values (/ (* s c) den) (/ (* sh (%cosh-double y)) den))))))

(defun %complex-trig (z function)
  ;; SINH and TANH interchange the circular and hyperbolic arguments
  ;; and swap the two results. COSH changes the sign of COS's imaginary part.
  (let ((proto (realpart z)) (x (%real-double (realpart z))) (y (%real-double (imagpart z))))
    (when (member function '(sinh cosh tanh)) (rotatef x y))
    (case function
      ((tan tanh)
       (multiple-value-bind (a b) (%complex-tan-parts x y)
         (if (eq function 'tan) (%complex-in-format proto a b) (%complex-in-format proto b a))))
      ((sin sinh)
       (let ((a (* (%sin-double x) (%cosh-double y))) (b (* (%cos-double x) (%sinh-double y))))
         (if (eq function 'sin) (%complex-in-format proto a b) (%complex-in-format proto b a))))
      ((cos cosh)
       (let ((a (* (%cos-double x) (%cosh-double y))) (b (* (%sin-double x) (%sinh-double y))))
         (%complex-in-format proto a (if (eq function 'cos) (- b) b)))))))

(defun %sin (x)
  (if (complexp x) (%complex-trig x 'sin) (%in-format x (%sin-double (%real-double x)))))

(defun %cos (x)
  (if (complexp x) (%complex-trig x 'cos) (%in-format x (%cos-double (%real-double x)))))

(defun %tan (x)
  (if (complexp x) (%complex-trig x 'tan) (%in-format x (%tan-double (%real-double x)))))


;;; atan for 0 <= T <= 1, reduced once more around pi/4.
(defun %atan-unit (v)
  (if (> v 0.41421356237309503d0)
      (+ (%quarter-pi) (%atan-unit-series (/ (- v 1d0) (+ v 1d0))))
      (%atan-unit-series v)))

(defun %atan-unit-series (v)
  (let ((v2 (* v v)) (power v))
    (%series (term v) (progn (setf power (* (- power) v2)) (/ power (+ (* 2 k) 1))))))

(defun %atan-double (x)
  (when (zerop x) (return-from %atan-double x))
  (let* ((a (abs x))
         (r (if (> a 1d0) (- (%half-pi) (%atan-unit (/ 1d0 a))) (%atan-unit a))))
    (if (minusp x) (- r) r)))

(defun %atan2-double (y x)
  (cond ((> (abs y) (abs x))
         (- (%float-sign y (%half-pi)) (%atan-double (/ x y))))
        ((> x 0d0) (%atan-double (/ y x)))
        ((< x 0d0) (if (minusp (%float-sign y)) (- (%atan-double (/ y x)) (%pi-double))
                       (+ (%atan-double (/ y x)) (%pi-double))))
        ;; Both zero: the signs choose among 0, -0, pi and -pi.
        ((minusp (%float-sign x)) (if (minusp (%float-sign y)) (- (%pi-double)) (%pi-double)))
        (t y)))

(defun %complex-atanh (z operation)
  ;; For ATAN, interchange the components before and after ATANH.
  (let* ((proto (realpart z)) (x (%real-double proto))
         (y (if (complexp z) (%real-double (imagpart z)) (%float-sign x 0d0))))
    (when (eq operation 'atan) (rotatef x y))
    (let* ((a (abs x)) (b (abs y)) (scale (max a b))
           (u (- 1d0 a)) (v (+ 1d0 a)))
      (when (and (zerop u) (zerop y))
        (error 'division-by-zero :operation operation :operands (list z)))
      (multiple-value-bind (re im)
          (if (> scale 1d150)
              ;; The leading correction to +/- i*pi/2 is 1/z.
              (let ((p (/ a scale)) (q (/ b scale)))
                (values (/ (/ p (+ (* p p) (* q q))) scale) (%float-sign y (%half-pi))))
              ;; log1p preserves the real part near the imaginary axis.
              ;; Close to a pole, avoid squaring a tiny denominator.
              (values (if (and (< (abs u) 1d-150) (< b 1d-150))
                          (* 0.5d0 (- (%log-magnitude v b) (%log-magnitude u b)))
                          (* 0.25d0 (%log1p-double (/ (* 4d0 a) (+ (* u u) (* b b))))))
                      (* 0.5d0 (%atan2-double (* 2d0 y) (- (* u v) (* b b))))))
        (setf re (%float-sign x re))
        (if (eq operation 'atan)
            (%complex-in-format proto im re)
            (%complex-in-format proto re im))))))

(defun %atan (y &optional (x nil x-p))
  (cond (x-p
         (%in-format (if (or (%double-p y) (%double-p x)) 1d0 1.0)
                     (%atan2-double (%real-double y) (%real-double x))))
        ((complexp y) (%complex-atanh y 'atan))
        (t (%in-format y (%atan-double (%real-double y))))))

(defun %asinh-double (x)
  (let ((a (abs x)))
    (cond ((< a 1d-16) x)
          ((> a 1d150) (%float-sign x (+ (%log-double a) (%ln2-hi) (%ln2-lo))))
          (t (%float-sign x (%log1p-double
                             (+ a (/ (* a a) (+ 1d0 (%sqrt-double (+ 1d0 (* a a))))))))))))

(defun %inverse-parts (x y)
  ;; For z = |x| + i|y|, let acosh(z) = h + i*t. Return h and
  ;; cosh(h)*sin(t). This gives both inverse angles via ATAN2 without
  ;; subtracting nearly equal numbers on either side of the cut.
  (let ((a (abs x)) (b (abs y)))
    (when (> (max a b) 1d150)
      (return-from %inverse-parts
        (values (+ (%log-magnitude a b) (%ln2-hi) (%ln2-lo)) b)))
    ;; For tiny b, use the leading terms before halving b can round
    ;; to zero. At the branch point both terms grow as sqrt(b).
    (when (< b 1d-150)
      (let ((side (%sqrt-double (* (abs (- a 1d0)) (+ a 1d0)))))
        (return-from %inverse-parts
          (cond ((< a 1d0) (values (/ b side) side))
                ((> a 1d0) (values (%asinh-double side) (* b (/ a side))))
                (t (let ((root (%sqrt-double b))) (values root root)))))))
    ;; u+iv = sqrt(z+1), p+iq = sqrt(z-1). Compute the larger
    ;; component of each root first so the smaller retains precision.
    (let* ((plus (+ a 1d0)) (minus (- a 1d0))
           (u (%sqrt-double (* 0.5d0 (+ (%hypot-double plus b) plus))))
           (v (/ b (* 2d0 u)))
           (p (%sqrt-double (* 0.5d0 (+ (%hypot-double minus b) (abs minus)))))
           (q (if (zerop p) 0d0 (/ b (* 2d0 p)))))
      (when (minusp minus) (rotatef p q))
      (values (%asinh-double (+ (* u p) (* v q))) (+ (* u q) (* v p))))))

(defun %complex-inverse (z operation)
  (let* ((proto (realpart z)) (x (%real-double proto))
         ;; Real ASIN and ACOS approach the negative cut from above
         ;; and the positive cut from below. Complex zeros carry a side.
         (y (cond ((complexp z) (%real-double (imagpart z)))
                  ((eq operation 'acosh) 0d0)
                  (t (%float-sign (- x) 0d0)))))
    (when (eq operation 'asinh) (rotatef x y))
    (multiple-value-bind (h side) (%inverse-parts x y)
      (case operation
        (asin (%complex-in-format proto (%atan2-double x side) (%float-sign y h)))
        (acos (%complex-in-format proto (%atan2-double side x) (- (%float-sign y h))))
        (asinh (%complex-in-format proto (%float-sign y h) (%atan2-double x side)))
        (acosh (%complex-in-format proto h (%float-sign y (%atan2-double side x))))))))

(defun %asin (x)
  (if (or (complexp x) (> (abs x) 1))
      (%complex-inverse x 'asin)
      (let ((d (%real-double x)))
        (%in-format x (%atan2-double d (%sqrt-double (* (- 1d0 d) (+ 1d0 d))))))))

(defun %acos (x)
  (if (or (complexp x) (> (abs x) 1))
      (%complex-inverse x 'acos)
      (let ((d (%real-double x)))
        (%in-format x (%atan2-double (%sqrt-double (* (- 1d0 d) (+ 1d0 d))) d)))))

(defun %half-exp (a)
  ;; Above 700 the reciprocal term in sinh and cosh is negligible.
  ;; Include the factor 1/2 before the last multiplication to avoid
  ;; overflowing exp(a) when the final result is representable.
  (let ((e (%exp-double (* 0.5d0 a)))) (* (* 0.5d0 e) e)))

(defun %sinh-double (x)
  (cond ((zerop x) x)
        ((< (abs x) 0.5d0)
         (let ((x2 (* x x)))
           (%series (term x) (/ (* term x2) (* (* 2 k) (+ (* 2 k) 1))))))
        ((> (abs x) 700d0) (%float-sign x (%half-exp (abs x))))
        (t (let ((e (%exp-double (abs x))))
             (%float-sign x (* 0.5d0 (- e (/ 1d0 e))))))))

(defun %cosh-double (x)
  (if (> (abs x) 700d0) (%half-exp (abs x))
      (let ((e (%exp-double (abs x)))) (* 0.5d0 (+ e (/ 1d0 e))))))

(defun %tanh-double (x)
  (cond ((> (abs x) 22d0) (if (minusp x) -1d0 1d0))
        ((< (abs x) 0.5d0) (/ (%sinh-double x) (%cosh-double x)))
        (t (let ((e (%exp-double (* 2d0 x)))) (/ (- e 1d0) (+ e 1d0))))))

(defun %sinh (x)
  (if (complexp x) (%complex-trig x 'sinh) (%in-format x (%sinh-double (%real-double x)))))

(defun %cosh (x)
  (if (complexp x) (%complex-trig x 'cosh) (%in-format x (%cosh-double (%real-double x)))))

(defun %tanh (x)
  (if (complexp x) (%complex-trig x 'tanh) (%in-format x (%tanh-double (%real-double x)))))


(defun %asinh (x)
  (if (complexp x) (%complex-inverse x 'asinh)
      (%in-format x (%asinh-double (%real-double x)))))

(defun %acosh (x)
  (if (or (complexp x) (< x 1))
      (%complex-inverse x 'acosh)
      (let* ((d (%real-double x)) (u (- d 1d0)))
        (%in-format x (if (> d 1d150)
                          (+ (%log-double d) (%ln2-hi) (%ln2-lo))
                          (%log1p-double (+ u (%sqrt-double (* u (+ d 1d0))))))))))

(defun %atanh (x)
  (when (or (complexp x) (> (abs x) 1))
    (return-from %atanh (%complex-atanh x 'atanh)))
  (when (= (abs x) 1) (error 'division-by-zero :operation 'atanh :operands (list x)))
  (let* ((d (%real-double x)) (a (abs d)))
    (%in-format x (%float-sign d (* 0.5d0 (%log1p-double (/ (* 2d0 a) (- 1d0 a))))))))

(defun %cis (x)
  (let ((d (%real-double x)) (proto (if (floatp x) x 1.0)))
    (complex (%in-format proto (%cos-double d)) (%in-format proto (%sin-double d)))))

(defun %phase (x)
  (if (complexp x)
      (%atan (imagpart x) (realpart x))
      (let ((proto (if (floatp x) x 1.0)))
        (if (minusp (if (floatp x) (%float-sign x) x))
            (%in-format proto (%pi-double))
            (%in-format proto 0d0)))))

;;; Neither zero, an infinity nor a NaN.
(defun %finite-nonzero-float-p (x)
  (multiple-value-bind (field fraction)
      (if (%double-p x)
          (let ((hi (egcl-prim:double-high x)))
            (values (ldb (byte 11 20) hi) (logior (ldb (byte 20 0) hi) (egcl-prim:double-low x))))
          (let ((bits (egcl-prim:single-bits x)))
            (values (ldb (byte 8 23) bits) (ldb (byte 23 0) bits))))
    (not (or (eql field (if (%double-p x) 2047 255))
             (and (eql field 0) (eql fraction 0))))))

;;; BASE to the nonzero integer POWER, rounded once in BASE's format.
;;; Square the odd mantissa as an integer, keeping 160 bits and a
;;; sticky bit, so neither overflow nor repeated rounding of a
;;; reciprocal intrudes. Out-of-range results overflow or underflow
;;; through a native multiply, which honors the trap mask.
(defun %float-integer-power (base power)
  (multiple-value-bind (m e negative) (%float-parts base)
    (loop while (evenp m) do (setf m (ash m -1) e (+ e 1)))
    (let ((n (abs power)) (rm 1) (re 0) (inexact nil)
          (one (if (and negative (oddp power)) (%float -1 base) (%float 1 base))))
      (flet ((trim (x)
               (let ((excess (- (integer-length x) 160)))
                 (if (> excess 0)
                     (progn (unless (eql (ldb (byte excess 0) x) 0) (setf inexact t))
                            (values (ash x (- excess)) excess))
                     (values x 0)))))
        (loop
          (when (oddp n)
            (multiple-value-bind (x shift) (trim (* rm m))
              (setf rm x re (+ re e shift))))
          (setf n (ash n -1))
          (when (eql n 0) (return))
          (multiple-value-bind (x shift) (trim (* m m))
            (setf m x e (+ e e shift)))))
      ;; Below the last kept bit, so a truncated value never looks
      ;; exact or lands on a rounding tie.
      (when inexact (setf rm (logior (ash rm 2) 1) re (- re 2)))
      (let* ((length (integer-length rm))
             (high (if (plusp power) (+ re length) (- 1 re length)))
             (double (%double-p base)) (limit (if double 1024 128)))
        ;; The magnitude is from 2^(HIGH-1) up to 2^HIGH.
        (cond ((> high limit) (%exp-overflow base one base power))
              ((< high (if double -1076 -151)) (%scale-float one -2000))
              (t (let ((magnitude
                         (if (plusp power)
                             (if (>= re 0) (ash rm re) (/ rm (ash 1 (- re))))
                             (if (>= re 0) (/ 1 (ash rm re)) (/ (ash 1 (- re)) rm)))))
                   (if (< high limit)
                       (* (%float magnitude base) one)
                       ;; Rounding up can reach 2^LIMIT. Round half of it.
                       (let ((half (%float (/ magnitude 2) base)))
                         (if (= half (%scale-float (%float 1 base) (- limit 1)))
                             (%exp-overflow base one base power)
                             (* 2 half one)))))))))))

;;; Principal value exp(power * log(base)) for noninteger exponents.
;;; Keep the log and product in double precision even for rational inputs.
;;; log(X) as an unevaluated sum of two doubles, about 2^-65 relative.
;;; With S = (F-1)/(F+1), log F = 2S(1 + S^2/3 + S^4/5 + ...). Only the
;;; terms from S^4 on are small enough to round to one double.
(defun %log-pair (x)
  (multiple-value-bind (mantissa exponent) (%float-parts x)
    (let* ((e (+ exponent (integer-length mantissa) -1))
           (f (%scale-float x (- e))))
      (when (> f 1.4142135623730951d0) (setf f (* f 0.5d0) e (+ e 1)))
      (let* ((n (- f 1d0)) (d (+ f 1d0)) (dl (- f (- d 1d0))) (s (/ n d)) (a (* 2d0 s)))
        (multiple-value-bind (p pl) (%two-product s d)
          (let ((sl (/ (- (- (- n p) pl) (* s dl)) d)))
            (multiple-value-bind (z zl) (%two-product s s)
              (let ((third (/ z 3d0)) (series 0d0))
                (multiple-value-bind (p pl) (%two-product third 3d0)
                  (loop for k in '(25d0 23d0 21d0 19d0 17d0 15d0 13d0 11d0 9d0 7d0 5d0)
                        do (setf series (+ (/ 1d0 k) (* z series))))
                  (setf series (* z z series))
                  (let* ((u (+ third series))
                         (ul (+ (- series (- u third))
                                (/ (+ (- (- z p) pl) zl (* 2d0 s sl)) 3d0))))
                    (multiple-value-bind (p pl) (%two-product a u)
                      (let* ((h (+ a p))
                             (l (+ (- p (- h a)) (+ pl (* a ul) (* 2d0 sl (+ 1d0 u)))))
                             (scaled (* e (%ln2-hi))) (high (+ scaled h))
                             (low (+ (- h (- high scaled)) (+ l (* e (%ln2-lo)))))
                             ;; Move all but the rounding error into the high part.
                             (sum (+ high low)))
                        (values sum (- low (- sum high)))))))))))))))

;;; exp(Y log X) for a product within the exponent range. A relative
;;; error in the logarithm becomes an absolute error in the argument of
;;; EXP, up to 700 times larger, so carry both parts to the end.
(defun %exp-log-product (x y)
  (multiple-value-bind (high low) (%log-pair x)
    (multiple-value-bind (p pl) (%two-product y high)
      (let* ((k (%float-truncate-integer (+ (* p 1.4426950408889634d0) (if (minusp p) -0.5d0 0.5d0))))
             (reduced (- p (* k (%ln2-hi)))) (rest (* k (%ln2-lo)))
             (r (- reduced rest)) (series 1d0)
             (rl (+ (- (- reduced r) rest) (+ pl (* y low)))))
        (loop for n in '(15d0 14d0 13d0 12d0 11d0 10d0 9d0 8d0 7d0 6d0 5d0 4d0 3d0)
              do (setf series (+ 1d0 (/ (* r series) n))))
        ;; RL can be 2^-44, so scale it by all of exp(R).
        (let ((tail (* 0.5d0 r r series)))
          (%scale-float (+ 1d0 (+ r (+ tail (* rl (+ 1d0 (+ r tail)))))) k))))))

;;; X^Y rounded once when Y is an integer, or becomes one while X has an
;;; exact square root, as in 4^1.5 = 2^3. No other power of a double is
;;; exact or halfway between two doubles, so return NIL for the rest.
(defun %exact-power (x y)
  (flet ((odd-parts (x)
           (multiple-value-bind (m e negative) (%float-parts x)
             (let ((zeros (- (integer-length (logand m (- m))) 1)))
               (values (ash m (- zeros)) (+ e zeros) negative)))))
    (multiple-value-bind (m e) (odd-parts x)
      (multiple-value-bind (n shift negative) (odd-parts y)
        (when (and (eql m 1) (eql e 0)) (return-from %exact-power 1d0))
        (loop while (< shift 0) do
          (let ((root (if (and (evenp e) (eql (logand m 7) 1))
                          (%float-truncate-integer (%sqrt-double (%float m 1d0)))
                          0)))
            (unless (eql (* root root) m) (return-from %exact-power nil))
            (setf m root e (ash e -1) shift (+ shift 1))))
        (%float-integer-power (%scale-float (%float m 1d0) e)
                              (* (if negative -1 1) (ash n shift)))))))

(defun %positive-power (proto x y base power)
  (let ((estimate (* y (%log-double x))))
    ;; Leave certain overflow and underflow to %EXPONENTIAL. Between
    ;; these bounds a result can still round to infinity or zero.
    (if (and (%finite-nonzero-float-p y) (< -746d0 estimate 709.8d0))
        (let ((value (or (%exact-power x y) (%exp-log-product x y))))
          (if (>= value (if (%double-p proto) (%bits-double #x7ff00000 0) 3.4028235677973366d38))
              (%exp-overflow proto 1d0 base power)
              (%check-power-underflow (%in-format proto value) base power)))
        (%exponential proto estimate nil base power))))

;;; (-X)^Y = X^Y (cos(pi Y) + i sin(pi Y)) for positive X. Take whole
;;; quarter turns out of Y before multiplying by pi, so that an integral
;;; or half-integral Y gives an exact zero part. The result is complex
;;; even when Y is integral, as the definition e^(Y log -X) requires.
(defun %negative-power (proto x y base power)
  (let ((estimate (* y (%log-double x))))
    (if (and (%finite-nonzero-float-p y) (< -746d0 estimate 709.78d0))
        (let* ((turns (%float-truncate-integer (+ (* 2d0 y) (if (minusp y) -0.5d0 0.5d0))))
               (angle (* (- y (* 0.5d0 turns)) (%pi-double)))
               (size (or (%exact-power x y) (%exp-log-product x y)))
               (c (* size (%cos-kernel angle))) (s (* size (%sin-kernel angle))))
          (flet ((component (value)
                   (if (and (not (%double-p proto)) (>= (abs value) 3.4028235677973366d38))
                       (%exp-overflow proto value base power)
                       (%in-format proto value))))
            ;; Subtract from zero so that a zero part stays positive.
            (multiple-value-bind (re im)
                (case (logand turns 3)
                  (0 (values c s)) (1 (values (- 0d0 s) c))
                  (2 (values (- 0d0 c) (- 0d0 s))) (t (values s (- 0d0 c))))
              (%check-power-underflow (complex (component re) (component im)) base power))))
        (%exponential proto estimate (* y (%pi-double)) base power))))

(defun %principal-power (base power)
  (let* ((a (realpart base)) (c (realpart power))
         (proto (if (or (%double-p a) (%double-p c)) 1d0 1.0))
         (complex-result (or (complexp base) (complexp power))))
    (cond ((zerop power)
           (if complex-result (complex proto (float 0 proto)) proto))
          ((zerop base)
           (unless (plusp c)
             (error 'division-by-zero :operation 'expt :operands (list base power)))
           (if complex-result (* base power) (float 0 proto)))
          ((and (not complex-result) (plusp a))
           ;; Preserve contagion when POWER is the only double.
           (if (= power 1/2)
               (%in-format proto (%sqrt-double (%real-double a)))
               (%positive-power proto (%real-double a) (%real-double power) base power)))
          ((not complex-result)
           (%negative-power proto (- (%real-double a)) (%real-double power) base power))
          (t
           (let* ((x (%real-double a))
                  ;; A negative real is on the upper lip of the cut.
                  (y (if (complexp base) (%real-double (imagpart base)) 0d0))
                  (u (%real-double c)) (v (%real-double (imagpart power)))
                  (m (%log-magnitude x y)) (theta (%atan2-double y x)))
             (%exponential proto (- (* u m) (* v theta)) (+ (* u theta) (* v m)) base power))))))
