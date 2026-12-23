;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Read in both the bootstrap compiler and the target numeric library.
;;; Keep all intermediate differences within the signed target fixnum range.
(defun %plusp (n)
  #+egcl
  (unless (typep n 'fixnum) (return-from %plusp (eq (%real-compare n 0) 1)))
  #-egcl (plusp n)
  #+egcl (typep n '(integer 1 4611686018427387903)))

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
  #+egcl
  (when (typep limit 'bignum)
    (%require (%plusp limit))
    ;; Draw 64 bits beyond the limit's width, so the residual bias of
    ;; reducing modulo LIMIT is below 2^-64.
    (let ((value 0) (bits 0) (width (+ (%integer-length limit) 64)))
      (loop while (< bits width) do
        (setf value (+ (%ash value 62) (%draw state)) bits (+ bits 62)))
      (return-from %bounded-random (%mod value limit))))
  (%require (and (typep limit 'fixnum) (%plusp limit)))
  ;; Reject the unused high end of the next power of two to avoid bias.
  (let ((mask 0) (top (- limit 1)) (value limit))
    (loop while (%plusp (- top mask)) do (setf mask (+ (+ mask mask) 1)))
    (loop while (not (%plusp (- limit value))) do
      (setf value (logand mask (%draw state))))
    value))

(defun %random-float (limit words)
  ;; Scale a uniform draw of the format's significand width into
  ;; [0, LIMIT). Rounding can reach LIMIT itself, which is excluded.
  (%require (and (floatp limit) (> limit 0)))
  (let* ((double (typep limit 'double-float))
         (scale (if double 9007199254740992 16777216))
         (value (* limit (/ (float (%bounded-random scale words) limit)
                            (float scale limit)))))
    (if (< value limit) value (float 0 limit))))

(declaim (special *generator*))
(defun %random (limit &optional state)
  ;; The target draws from *RANDOM-STATE*. The preview host keeps its
  ;; private generator, because it does not load integers.lisp.
  #+egcl
  (let ((words (%random-state-words (or state (%default-random-state)))))
    (if (floatp limit)
        (%random-float limit words)
        (%bounded-random limit words)))
  #-egcl
  (progn
    (unless (and (boundp '*generator*) *generator*)
      (setf *generator* (%initial-state)))
    (%bounded-random limit (if state (%random-state-words state) *generator*))))

(defun %zerop (x)
  #-egcl (zerop x)
  #+egcl (if (typep x 'fixnum) (eq x 0) (%number-equal x 0)))

(defun %ordered (relation first more)
  (loop for next in more do
    (let ((order (%real-compare first next)))
      (unless (cond ((eq order 0) (not (or (eq relation :<) (eq relation :>))))
                    ((eq order -1) (or (eq relation :<) (eq relation :<=)))
                    (t (or (eq relation :>) (eq relation :>=))))
        (return-from %ordered nil)))
    (setf first next))
  t)

;;; Indirect calls (for example SORT predicates) also need a binary
;;; entry without a rest cons. Unary calls still validate the operand.
(defun %< (x &optional (y nil supplied) &rest more)
  (if supplied
      (and (eq (%real-compare x y) -1) (or (null more) (%ordered :< y more)))
      (progn (%real-compare x x) t)))

(defun %> (x &optional (y nil supplied) &rest more)
  (if supplied
      (and (eq (%real-compare x y) 1) (or (null more) (%ordered :> y more)))
      (progn (%real-compare x x) t)))

(defun %<= (x &optional (y nil supplied) &rest more)
  (if supplied
      (and (not (eq (%real-compare x y) 1)) (or (null more) (%ordered :<= y more)))
      (progn (%real-compare x x) t)))

(defun %>= (x &optional (y nil supplied) &rest more)
  (if supplied
      (and (not (eq (%real-compare x y) -1)) (or (null more) (%ordered :>= y more)))
      (progn (%real-compare x x) t)))

;;; Equality accepts complex numbers, unlike ordered comparisons.
(defun %number-equal (x y)
  (when (and (typep x 'fixnum) (typep y 'fixnum))
    (return-from %number-equal (eq x y)))
  (unless (numberp x) (error 'type-error :datum x :expected-type 'number))
  (unless (numberp y) (error 'type-error :datum y :expected-type 'number))
  (if (or (complexp x) (complexp y))
      (and (eq (%real-compare (realpart x) (realpart y)) 0)
           (eq (%real-compare (imagpart x) (imagpart y)) 0))
      (eq (%real-compare x y) 0)))

(defun %= (x &rest xs)
  (unless xs (unless (numberp x) (error 'type-error :datum x :expected-type 'number)))
  (dolist (y xs t)
    (unless (%number-equal x y) (return-from %= nil))
    (setf x y)))

;;; Integers are tagged fixnums or heap bignums. All unbounded
;;; interval tests enter here, including bare INTEGER.
(defun %integer-range (value low low-open high high-open)
  (and (or (typep value 'fixnum) (typep value 'bignum))
       (or (null low) (if low-open (< low value) (not (< value low))))
       (or (null high) (if high-open (< value high) (not (< high value))))))

(defun %byte-width-p (value width signed)
  (and (or (typep value 'fixnum) (typep value 'bignum))
       (if signed
           (< (%integer-length value) width)
           (and (not (< value 0)) (not (< width (%integer-length value)))))))

(defun %1+ (n) (+ n 1))
(defun %1- (n) (- n 1))

(defun %/= (first &rest more)
  ;; Compare each argument with every later argument, not just its neighbor.
  (unless more (unless (numberp first) (error 'type-error :datum first :expected-type 'number)))
  (loop while more do
    (dolist (next more)
      (when (%number-equal first next) (return-from %/= nil)))
    (setf first (car more) more (cdr more)))
  t)

;;; %PRODUCT multiplies tagged fixnums directly and passes ratios to
;;; the same exact arithmetic helper as %RATIONAL-DIVIDE.
#-egcl
(defun %product (x y)
  ;; The hosted reader runs %PARSE-INTEGER before target lowering.
  (* x y))

(defun %* (&optional (x 1) (y 1) &rest more)
  (let ((product (%product x y)))
    (dolist (factor more) (setf product (%product product factor)))
    product))

(defun %byte (size position)
  ;; Separate checks, so a failure names the offending argument.
  (%require (typep size '(integer 0 4611686018427387903)))
  (%require (typep position '(integer 0 4611686018427387903)))
  (cons size position))

(defun %extract-bits (size position number)
  ;; Above the sign bit an arithmetic shift yields only sign extension.
  (when (< 62 position) (setf position 62))
  (when (< 62 size)
    (%require (not (< number 0)))
    (setf size 62))
  ;; Shift a word of 62 ones to avoid constructing positive 2^62.
  (logand (%ash-right number position)
          (%ash-right 4611686018427387903 (- 62 size))))

(defun %ldb (spec number)
  #+egcl
  (unless (and (typep number 'fixnum)
               (or (not (< 62 (car spec))) (not (< number 0))))
    (%require (%integerp number))
    ;; Bignums, and wide fields of negative fixnums, use exact shifts.
    (return-from %ldb
      (logand (%ash number (- 0 (cdr spec))) (- (%ash 1 (car spec)) 1))))
  (%require (typep number 'fixnum))
  (%extract-bits (car spec) (cdr spec) number))

(defun %min (x &rest more)
  (unless more (%real-compare x x))
  (dolist (y more)
    (when (eq (%real-compare y x) -1) (setf x y)))
  x)

(defun %max (x &rest more)
  (unless more (%real-compare x x))
  (dolist (y more)
    (when (eq (%real-compare x y) -1) (setf x y)))
  x)

(defun %bit-operand (x)
  (unless (%integerp x) (error 'type-error :datum x :expected-type 'integer))
  x)

(defun %logand (&rest numbers)
  (let ((result -1))
    (dolist (x numbers) (setf result (logand result (%bit-operand x))))
    result))

(defun %lognot (x) (- -1 (%bit-operand x)))
(defun %logandc2 (x y) (logand (%bit-operand x) (%lognot y)))

(defun %binary-logxor (x y)
  ;; For fixnums, X xor Y is (X ior Y) - (X and Y), with no overflow.
  ;; Otherwise the two sets of bits are disjoint, so addition has no carry.
  (if (and (typep x 'fixnum) (typep y 'fixnum))
      (- (+ x (logand y (- -1 x))) (logand x y))
      (+ (%logandc2 x y) (%logandc2 y x))))

(defun %logxor (&rest numbers)
  (let ((result 0))
    (dolist (x numbers result) (setf result (%binary-logxor result x)))))

(defun %binary-logior (x y)
  ;; Add only the bits absent from X. No carry can overflow a fixnum.
  (if (and (typep x 'fixnum) (typep y 'fixnum))
      (+ x (logand y (- -1 x)))
      (- -1 (logand (%lognot x) (%lognot y)))))

(defun %logior (&rest numbers)
  (let ((inverse -1))
    (dolist (x numbers) (setf inverse (logand inverse (%lognot x))))
    (%lognot inverse)))

(defun %logbitp (index number)
  ;; Shift down instead of constructing a byte with a bounded position.
  ;; An arbitrarily large index reads the infinite sign extension.
  #+egcl
  (progn
    (unless (and (%integerp index) (not (minusp index)))
      (error 'type-error :datum index :expected-type '(integer 0 *)))
    (eq 1 (logand 1 (%ash (%bit-operand number) (- index)))))
  #-egcl (eq 1 (%ldb (%byte 1 index) number)))

#+egcl
(defun %ash (x count)
  (unless (and (typep x 'fixnum) (typep count 'fixnum))
    ;; A bignum count shifts every bit out, or cannot be represented.
    (when (and (%integerp x) (typep count 'bignum)
               (or (%minusp count) (eq x 0)))
      (return-from %ash (if (%minusp x) -1 0)))
    (%require (and (%integerp x) (typep count 'fixnum)))
    (return-from %ash (%integer-operation 4 x count)))
  ;; Clamp before negation, including the most negative fixnum.
  (if (eq (%real-compare count 0) -1)
      (%ash-right x (if (eq (%real-compare count -62) -1) 62 (- 0 count)))
      (%integer-operation 4 x count)))

#-egcl
(defun %ash (x count)
  (%require (and (typep x 'fixnum) (typep count 'fixnum)))
  (cond ((eq x 0) 0)
        ((< count -61) (if (< x 0) -1 0))
        ;; Saturate before negating the count, including MIN-FIXNUM.
        ((< count 0) (%ash-right x (- 0 count)))
        (t (dotimes (i count) (setf x (+ x x))) x)))

;;; Keep the public arguments until after validation. Reducing a ratio
;;; first would report cross products instead of the caller's operands.
#+egcl
(defun %check-division (operation x y)
  (unless (realp x) (error 'type-error :datum x :expected-type 'real))
  (unless (realp y) (error 'type-error :datum y :expected-type 'real))
  (when (or (eq y 0) (and (floatp y) (eq (%real-compare y 0) 0)))
    (error 'division-by-zero :operation operation :operands (list x y))))

(defun %division (x y)
  (%require (and (typep x 'fixnum) (typep y 'fixnum) (not (eq y 0))))
  #-egcl (truncate x y)
  ;; Return both signed values without allocating a quotient/remainder vector.
  #+egcl (let ((q (%integer-operation 13 x y)))
           (values q (- x (%product q y)))))

(defun %ceiling (x &optional (y 1))
  #+egcl
  (unless (and (typep x 'fixnum) (typep y 'fixnum) (not (eq y 0)))
    (%check-division 'ceiling x y)
    (return-from %ceiling (%ceiling-rational x y)))
  (multiple-value-bind (q r) (%division x y)
    (if (and (not (eq r 0)) (eq (< r 0) (< y 0)))
        (values (+ q 1) (- r y))
        (values q r))))

(defun %mod (x y)
  #+egcl
  (unless (and (typep x 'fixnum) (typep y 'fixnum) (not (eq y 0)))
    (%check-division 'mod x y)
    (return-from %mod (nth-value 1 (%floor x y))))
  (multiple-value-bind (q r) (%division x y)
    (declare (ignore q))
    (if (or (eq r 0) (eq (< r 0) (< y 0))) r (+ r y))))

(defun %digit-char-p (character &optional (radix 10))
  (%require (typep radix '(integer 2 36)))
  (let* ((code (char-code character))
         (digit (cond ((typep code '(integer 48 57)) (- code 48))
                      ((typep code '(integer 65 90)) (- code 55))
                      ((typep code '(integer 97 122)) (- code 87)))))
    (and digit (< digit radix) digit)))

(defun %integer-space (c)
  (or (eq c #\Space) (eq c #\Tab) (eq c #\Newline) (eq c #\Return) (eq c #\Page)))

;;; Adapted from Evergreen lib/boot.lisp, Copyright (C) 2026 Anthony Green.
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(defun %parse-integer (string &key (start 0) end (radix 10) junk-allowed)
  (%require (and (stringp string) (typep radix '(integer 2 36))))
  (let ((limit (or end (length string))) (i start) (negative nil) (any nil) (value 0))
    (%require (and (typep start '(integer 0 4294967293))
                   (typep limit '(integer 0 4294967293))
                   (not (< limit start)) (not (< (length string) limit))))
    (loop while (and (< i limit) (%integer-space (char string i))) do (incf i))
    (when (< i limit)
      (let ((sign (char string i)))
        (cond ((eq sign #\+) (incf i))
              ((eq sign #\-) (setf negative t) (incf i)))))
    ;; Select the decimal loop once. Its unsigned range test covers
    ;; exactly the decimal digits accepted by %DIGIT-CHAR-P.
    ;; Accumulate with the requested sign so MIN-FIXNUM fits.
    (if (eql radix 10)
        (loop while (< i limit) do
          (let ((digit (- (char-code (char string i)) 48)))
            (unless (typep digit '(integer 0 9)) (return))
            (setf value (+ (%product value 10) (if negative (- 0 digit) digit))
                  any t)
            (incf i)))
        (loop while (< i limit) do
          (let ((digit (%digit-char-p (char string i) radix)))
            (unless digit (return))
            (setf value (+ (%product value radix) (if negative (- 0 digit) digit))
                  any t)
            (incf i))))
    (unless junk-allowed
      (loop while (and (< i limit) (%integer-space (char string i))) do (incf i))
      (unless (and any (eq i limit)) (error 'parse-error)))
    (values (and any value) i)))

;; Every unsigned decimal with at most 18 digits fits in a fixnum.
;; Leave signs, whitespace, and the error protocol to the general parser.
(defun %parse-decimal (string)
  (when (stringp string)
    (let ((n (length string)) (value 0))
      (when (typep n '(integer 1 18))
        (dotimes (i n (return-from %parse-decimal (values value n)))
          (let ((digit (- (char-code (char string i)) 48)))
            (unless (typep digit '(integer 0 9)) (return))
            (setf value (+ (%product value 10) digit)))))))
  (%parse-integer string))

#+egcl
(progn
  (defun %integerp (x) (or (typep x 'fixnum) (typep x 'bignum)))

  (defun %minusp (x)
    (if (typep x 'fixnum) (typep x '(integer -4611686018427387904 -1))
        (eq (%real-compare x 0) -1)))

  (defun %abs (x)
    ;; Clearing the sign bit takes -0.0 to +0.0 without changing precision.
    (cond ((typep x 'single-float)
           (egcl-prim:bits-single (logand #x7fffffff (egcl-prim:single-bits x))))
          ((typep x 'double-float)
           (egcl-prim:words-double (egcl-prim:double-low x)
                                   (logand #x7fffffff (egcl-prim:double-high x))))
          ((typep x 'complex)
           (let ((re (%complex-real x)) (im (%complex-imag x)))
             (if (floatp re)
                 (%in-format re (%hypot-double (%real-double re) (%real-double im)))
                 (%sqrt (+ (* re re) (* im im))))))
          ((not (numberp x)) (error 'type-error :datum x :expected-type 'number))
          ((%minusp x) (- 0 x))
          (t x)))

  (defun %gcd (&rest integers)
    ;; Keep the divisor signed until the last step. MIN-FIXNUM can
    ;; occur even when the final positive answer fits in a fixnum.
    (let ((a 0))
      (dolist (b integers)
        (%require (%integerp b))
        (if (and (typep a 'fixnum) (typep b 'fixnum))
            (loop while (not (eq b 0)) do
              (let ((r (%mod a b)))
                (setf a b b r)))
            (setf a (%integer-operation 11 a b))))
      (%abs a)))

  (defun %integer-length (x)
    (unless (typep x 'fixnum)
      (%require (typep x 'bignum))
      (return-from %integer-length (%integer-operation 8 x 0)))
    (let ((n (if (%minusp x) (%lognot x) x)) (bits 0))
      (dolist (shift '(32 16 8 4 2 1))
        (let ((upper (%ash n (- 0 shift))))
          (unless (eq upper 0)
            (setf n upper bits (+ bits shift)))))
      (+ bits n)))

  ;; Floating division must reach the processor, including both signs
  ;; of zero. Exact division by zero is independent of the trap mask.
  (defun %exact-zero-divisor-p (x y)
    (unless (numberp y) (error 'type-error :datum y :expected-type 'number))
    (and (eq y 0) (rationalp x)))

  (defun %/ (x &optional (y nil supplied) &rest more)
    (if supplied
        (progn
          (unless (or (typep x 'fixnum) (numberp x))
            (error 'type-error :datum x :expected-type 'number))
          (when (%exact-zero-divisor-p x y)
            (error 'division-by-zero :operation '/ :operands (list* x y more)))
          (let ((result (%rational-divide x y)))
            (dolist (divisor more result)
              (when (%exact-zero-divisor-p result divisor)
                (error 'division-by-zero :operation '/ :operands (list* x y more)))
              (setf result (%rational-divide result divisor)))))
        (progn
          (when (%exact-zero-divisor-p 1 x)
            (error 'division-by-zero :operation '/ :operands (list x)))
          (%rational-divide 1 x))))

  ;; Keep the exponent nonpositive so MIN-FIXNUM needs no negation.
  ;; Square only when another bit remains, avoiding spurious overflow.
  (defun %integer-power (base exponent)
    (let ((result 1))
      (loop while (not (eq exponent 0)) do
        (progn
          (when (eq (logand exponent 1) 1)
            (setf result (%product result base) exponent (+ exponent 1)))
          (setf exponent (%ash exponent -1))
          (unless (eq exponent 0) (setf base (%product base base)))))
      result))

  (defun %expt (base power)
    (unless (integerp power)
      (return-from %expt (%principal-power base power)))
    (when (complexp base)
      ;; Rational components stay exact. Invert first for negative powers
      ;; so a large floating base need not overflow before division.
      (when (zerop power)
        (let ((part (realpart base)))
          (return-from %expt
            (if (floatp part) (complex (float 1 part) (float 0 part)) 1))))
      (let ((result (if (minusp power)
                        (%integer-power (%rational-divide 1 base) power)
                        (%integer-power base (- power)))))
        (return-from %expt
          (if (zerop base) result (%check-power-underflow result base power)))))
    ;; A finite float base rounds its exact power once. Zeros,
    ;; infinities and NaNs multiply in their format.
    (when (and (floatp base) (not (eq power 0)) (%finite-nonzero-float-p base))
      (return-from %expt
        (%check-power-underflow (%float-integer-power base power) base power)))
    (when (floatp base)
      (let ((result (if (typep base 'double-float) 1d0 1.0))
            (n (if (< power 0) (- 0 power) power)) (square base))
        (loop while (not (eq n 0)) do
          (when (eq (logand n 1) 1) (setf result (* result square)))
          (setf n (%ash n -1))
          (unless (eq n 0) (setf square (* square square))))
        (return-from %expt (if (< power 0) (/ 1 result) result))))
    (%require (typep base '(or fixnum bignum ratio)))
    (let* ((negative (< power 0))
           (n (if negative power (- 0 power)))
           (top (%integer-power (%rational-numerator base) n))
           (bottom (%integer-power (%rational-denominator base) n)))
      (if negative (%rational-divide bottom top) (%rational-divide top bottom))))

  (defun %numerator (x) (%rational-numerator x))
  (defun %denominator (x) (%rational-denominator x))

  (defun %complexp (x) (typep x 'complex))

  (defun %complex (real &optional (imag 0))
    ;; Only an exact rational zero collapses the pair. Floating zeros
    ;; keep both their format and their sign.
    (if (and (eq imag 0) (typep real '(or fixnum bignum ratio)))
        real
        (%make-complex real imag)))

  ;; The complex accessors are unchecked primitives: test first.
  (defun %realpart (x)
    (cond ((typep x '(or fixnum bignum ratio single-float double-float)) x)
          ((complexp x) (%complex-real x))
          (t (error 'type-error :datum x :expected-type 'number))))

  (defun %imagpart (x)
    (cond ((typep x '(or fixnum bignum ratio)) 0)
          ;; CLHS IMAGPART: (* 0 x) preserves the sign of a finite float.
          ((floatp x) (%product 0 x))
          ((complexp x) (%complex-imag x))
          (t (error 'type-error :datum x :expected-type 'number)))))
