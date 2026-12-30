;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Integer and rational functions for the target number library.
;;; Fixnum arguments are complete. A ratio argument is reduced to an
;;; integer division of cross products. Floats wait for float lowering.

(defun %numberp (x) (typep x '(or fixnum bignum ratio single-float double-float complex)))
(defun %realp (x) (typep x '(or fixnum bignum ratio single-float double-float)))
(defun %rationalp (x) (typep x '(or fixnum bignum ratio)))

;;; Exact integer division in the runtime. MODE 0 floors, 1 takes the
;;; ceiling, 2 truncates and 3 rounds to even. The divisor is nonzero.
(defun %integer-divide (mode x y)
  (let ((pair (%integer-operation mode x y)))
    (values (svref pair 0) (svref pair 1))))
(defun %floatp (x) (typep x '(or single-float double-float)))

(defun %truncate-integers (x y)
  (if (and (typep x 'fixnum) (typep y 'fixnum))
      (%division x y)
      (%integer-divide 2 x y)))

;;; Divide X by Y and return the truncated quotient and the remainder.
(defun %truncate-rationals (x y operation)
  (when (or (floatp x) (floatp y))
    (return-from %truncate-rationals (%truncate-floats x y operation)))
  (when (and (typep x 'fixnum) (typep y 'fixnum) (not (eq y 0)))
    (return-from %truncate-rationals (%truncate-integers x y)))
  (%check-division operation x y)
  (let ((q (%truncate-integers (* (%rational-numerator x) (%rational-denominator y))
                               (* (%rational-denominator x) (%rational-numerator y)))))
    (values q (- x (* q y)))))

(defun %truncate (x &optional (y 1))
  (%truncate-rationals x y 'truncate))

(defun %rem (x y)
  (multiple-value-bind (q r) (%truncate-rationals x y 'rem)
    (declare (ignore q))
    r))

(defun %floor (x &optional (y 1))
  (multiple-value-bind (q r) (%truncate-rationals x y 'floor)
    (if (and (not (zerop r)) (not (eq (%minusp r) (%minusp y))))
        (values (- q 1) (+ r y))
        (values q r))))

;;; Ties go to the even quotient.
(defun %round (x &optional (y 1))
  (multiple-value-bind (q r) (%truncate-rationals x y 'round)
    (if (zerop r)
        (values q r)
        (let* ((half (%abs r)) (rest (- (%abs y) half))
               (away (if (eql half rest) (eq (logand q 1) 1) (< rest half))))
          (cond ((not away) (values q r))
                ((eq (%minusp x) (%minusp y)) (values (+ q 1) (- r y)))
                (t (values (- q 1) (+ r y))))))))

(defun %signum (x)
  ;; Return the original zero, including the sign and float format.
  (cond ((%zerop x) x)
        ((typep x 'single-float) (if (%minusp x) -1.0 1.0))
        ((typep x 'double-float) (if (%minusp x) -1.0d0 1.0d0))
        ((%complexp x) (%rational-divide x (%abs x)))
        ((%minusp x) -1)
        (t 1)))

(defun %conjugate (x)
  (if (%complexp x) (%complex (%realpart x) (- (%imagpart x))) x))


(defun %isqrt (n)
  (when (typep n 'bignum)
    (%require (%plusp n))
    (return-from %isqrt (%integer-operation 12 n 0)))
  (%require (and (typep n 'fixnum) (not (< n 0))))
  (if (< n 2)
      n
      ;; Newton's method from an overestimate decreases monotonically.
      (let ((x (%ash 1 (%ash-right (+ (%integer-length n) 1) 1))))
        (loop while t do
          (let ((next (%ash-right (+ x (%truncate-integers n x)) 1)))
            (unless (< next x) (return-from %isqrt x))
            (setf x next))))))

(defun %lcm (&rest integers)
  (let ((result 1))
    (dolist (n integers)
      (%require (%integerp n))
      (setf result (if (or (eq n 0) (eq result 0))
                       0
                       (%abs (* (%truncate-integers result (%gcd result n)) n)))))
    result))

(defun %logcount (n)
  (unless (typep n 'fixnum)
    (%require (typep n 'bignum))
    (return-from %logcount (%integer-operation 9 n 0)))
  ;; Add neighbouring fields in parallel (Hacker's Delight 5-1). X is
  ;; below 2^62, so each mask and partial sum stays a fixnum. Shifts and
  ;; adds replace the final multiplication, which would overflow.
  (let ((x (if (< n 0) (%lognot n) n)))
    (setf x (- x (logand (%ash-right x 1) #x1555555555555555)))
    (setf x (+ (logand x #x3333333333333333) (logand (%ash-right x 2) #x3333333333333333)))
    (setf x (logand (+ x (%ash-right x 4)) #x0f0f0f0f0f0f0f0f))
    (setf x (+ x (%ash-right x 8)))
    (setf x (+ x (%ash-right x 16)))
    (logand (+ x (%ash-right x 32)) #x7f)))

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
  ;; The constant and projection functions also require two integers.
  (%bit-operand a)
  (%bit-operand b)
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

;;; Universal time counts seconds from 1900-01-01T00:00:00Z. TIME-ZONE
;;; is hours west of Greenwich. Without one, use the local offset
;;; and daylight-saving adjustment for the requested instant.
(defun %days-from-civil (year month day)
  ;; Howard Hinnant's proleptic Gregorian day count from 1970-01-01.
  (let* ((y (if (<= month 2) (- year 1) year))
         (era (%floor y 400))
         (yoe (- y (* era 400)))
         (doy (+ (%floor (+ (* 153 (if (> month 2) (- month 3) (+ month 9))) 2) 5) (- day 1)))
         (doe (+ (* yoe 365) (%floor yoe 4) (- 0 (%floor yoe 100)) doy)))
    (+ (* era 146097) doe -719468)))

(defun %civil-from-days (z)
  (let* ((z (+ z 719468))
         (era (%floor z 146097))
         (doe (- z (* era 146097)))
         ;; Discount leap days, restore non-leap centuries, then account
         ;; for February 29 at the very end of the 400-year era.
         (yoe (%floor (- (+ doe (%floor doe 36524)) (+ (%floor doe 1460) (%floor doe 146096))) 365))
         (doy (- doe (- (+ (* 365 yoe) (%floor yoe 4)) (%floor yoe 100))))
         (mp (%floor (+ (* 5 doy) 2) 153))
         (day (+ (- doy (%floor (+ (* 153 mp) 2) 5)) 1))
         (month (if (< mp 10) (+ mp 3) (- mp 9)))
         (year (+ yoe (* era 400))))
    (values (if (<= month 2) (+ year 1) year) month day)))

;;; Days from 1900-01-01 to 1970-01-01.
(defun %unix-epoch-days () 25567)

(defun %zone-seconds (time-zone)
  (%require (%rationalp time-zone))
  (%floor (* time-zone 3600)))

;;; Universal time counts seconds from 1900-01-01 UTC.
(defun %unix-offset () (* (%unix-epoch-days) 86400))

;;; The local time zone at universal TIME, in hours west of UTC
;;; excluding daylight saving, and whether daylight saving applies.
(defun %local-zone (time)
  (let ((code (egcl-prim:clock 4 (- time (%unix-offset)))))
    (if code
        (multiple-value-bind (east dst) (%floor code 2)
          (let ((dst (= dst 1)))
            (values (/ (- (if dst 3600 0) east) 3600) dst)))
        (values 0 nil))))

(defun %encode-universal-time (second minute hour date month year &optional (time-zone nil zone-p))
  (let* ((full (cond ((>= year 100) year) ((< year 76) (+ year 2000)) (t (+ year 1900))))
         (utc (+ (* (+ (%days-from-civil full month date) (%unix-epoch-days)) 86400)
                 (* hour 3600) (* minute 60) second)))
    (if zone-p
        (+ utc (%zone-seconds time-zone))
        ;; Find the offset in force at the result, which may differ from
        ;; the one at the naive guess across a daylight saving change.
        (let ((guess utc))
          (dotimes (i 2 guess)
            (multiple-value-bind (zone dst) (%local-zone guess)
              (setf guess (+ utc (%zone-seconds (if dst (- zone 1) zone))))))))))

(defun %decode-universal-time (time &optional (time-zone nil zone-p))
  (multiple-value-bind (zone dst) (if zone-p (values time-zone nil) (%local-zone time))
    (multiple-value-bind (days seconds)
        (%floor (- time (%zone-seconds (if dst (- zone 1) zone))) 86400)
      (multiple-value-bind (year month date) (%civil-from-days (- days (%unix-epoch-days)))
        (multiple-value-bind (hour rest) (%floor seconds 3600)
          (multiple-value-bind (minute second) (%floor rest 60)
            ;; 1900-01-01 was a Monday, day 0.
            (values second minute hour date month year (%mod days 7) dst zone)))))))

(defun %get-universal-time () (+ (egcl-prim:clock 2) (%unix-offset)))

(defun %get-decoded-time () (%decode-universal-time (%get-universal-time)))

;;; Internal time units are microseconds (INTERNAL-TIME-UNITS-PER-SECOND).
(defun %get-internal-real-time () (egcl-prim:clock 0))

(defun %get-internal-run-time () (egcl-prim:clock 1))


;;; A random state owns a copy of the generator's 56 words. NIL copies
;;; the current generator, T seeds a fresh one from OS entropy.
(defstruct (%random-state (:constructor %wrap-random-state (words)) (:copier nil))
  words)

;;; A readable #S form is ordinary input. Validate every word and the
;;; cursor, and keep the generator independent of any shared reader data.
(defun %restore-random-state (words)
  (unless (and (simple-vector-p words) (= (length words) 56)
               (typep (aref words 55) '(integer 0 54)))
    (error "Invalid random state or cursor"))
  (let ((copy (make-array 56)) (has-odd nil))
    (dotimes (i 55)
      (let ((word (aref words i)))
        (unless (typep word '(integer 0 4611686018427387903))
          (error "Invalid random state word ~D" i))
        (when (oddp word) (setf has-odd t))
        (setf (aref copy i) word)))
    (unless has-odd (error "Random state needs an odd history word"))
    (setf (aref copy 55) (aref words 55))
    (%wrap-random-state copy)))


;;; The current *RANDOM-STATE*. Before the image binds it, as in a saved
;;; application resuming outside its entry, share one private generator.
(declaim (special *random-state*))
(defun %default-random-state ()
  (if (and (boundp '*random-state*) (%random-state-p *random-state*))
      *random-state*
      (progn
        (unless (and (boundp '*generator*) *generator*)
          (setf *generator* (%initial-state)))
        (%wrap-random-state *generator*))))

;;; Fill BYTES, a simple (UNSIGNED-BYTE 8) vector, from START to END
;;; with bytes from the OS's cryptographic generator: getrandom on Linux,
;;; ProcessPrng on Windows (runtime/src/code/crypto.rs, selector 9).
(defun %fill-os-random-bytes (bytes start end)
  (unless (egcl-prim:crypto-block 9 bytes start end)
    (error "Could not read OS random bytes"))
  bytes)

;;; 55 words of OS entropy, at least one odd so the lagged Fibonacci
;;; generator has its full period.
(defun %entropy-state ()
  (let ((bytes (make-array 440 :element-type '(unsigned-byte 8)))
        (state (make-array 56 :initial-element 0)))
    (%fill-os-random-bytes bytes 0 440)
    (dotimes (i 55)
      (let ((word 0))
        (dotimes (j 8) (setf word (logior (ash word 8) (aref bytes (+ (* i 8) j)))))
        (setf (aref state i) (logand word 4611686018427387903))))
    (setf (aref state 0) (logior (aref state 0) 1))
    state))

(defun %make-random-state (&optional state)
  (let ((source (cond ((null state) (%random-state-words (%default-random-state)))
                      ;; The image binds the first *RANDOM-STATE* from T before
                      ;; streams exist. That one stays reproducible.
                      ((eq state t)
                       (if (and (boundp '*random-state*) (%random-state-p *random-state*))
                           (%entropy-state)
                           (%initial-state)))
                      ((%random-state-p state) (%random-state-words state))
                      (t (error 'type-error :datum state :expected-type '(or (member nil t) random-state)))))
        (words (make-array 56)))
    (dotimes (i 56) (setf (aref words i) (aref source i)))
    (%wrap-random-state words)))

(defun %ceiling-rational (x y)
  (multiple-value-bind (q r) (%floor x y)
    (if (zerop r) (values q r) (values (+ q 1) (- r y)))))
