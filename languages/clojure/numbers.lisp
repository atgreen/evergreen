;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; A fixnum is always in range. Test for it first: the 64-bit limits
;; are bignums here, and comparing with one costs hundreds of
;; nanoseconds.
(defun fixed-integer-p (x)
  (or (typep x 'fixnum) (small-int-p x)
      (and (integerp x) (<= -9223372036854775808 x 9223372036854775807))))

;; These are literal fields, so they stay out of the namespace's Vars.
;; For floating types MIN_VALUE is the smallest positive subnormal.
(defparameter *numeric-fields* (make-hash-table :test 'equal))
(flet ((field (class name value)
         (let ((key (concatenate 'string class "/" name)))
           (setf (gethash key *numeric-fields*) value
                 (gethash (concatenate 'string "java.lang." key) *numeric-fields*) value))))
  (loop for (class bits kind) in '(("Byte" 8 :byte) ("Short" 16 :short)
                                   ("Integer" 32 :int) ("Long" 64)
                                   ("Float" 32) ("Double" 64)) do
    (field class "SIZE" (small-int :int bits))
    (field class "BYTES" (small-int :int (/ bits 8)))
    (when (or kind (equal class "Long"))
      (let ((bound (ash 1 (1- bits))))
        (field class "MIN_VALUE" (if kind (small-int kind (- bound)) (- bound)))
        (field class "MAX_VALUE" (if kind (small-int kind (1- bound)) (1- bound))))))
  (field "Float" "MIN_VALUE" least-positive-single-float)
  (field "Float" "MIN_NORMAL" least-positive-normalized-single-float)
  (field "Float" "MAX_VALUE" most-positive-single-float)
  (field "Float" "NaN" (egcl-prim:bits-single #x7fc00000))
  (field "Float" "POSITIVE_INFINITY" (egcl-prim:bits-single #x7f800000))
  (field "Float" "NEGATIVE_INFINITY" (egcl-prim:bits-single #xff800000))
  (field "Double" "MIN_VALUE" least-positive-double-float)
  (field "Double" "MIN_NORMAL" least-positive-normalized-double-float)
  (field "Double" "MAX_VALUE" most-positive-double-float)
  (field "Double" "NaN" (egcl-prim:words-double 0 #x7ff80000))
  (field "Double" "POSITIVE_INFINITY" (egcl-prim:words-double 0 #x7ff00000))
  (field "Double" "NEGATIVE_INFINITY" (egcl-prim:words-double 0 #xfff00000)))

(defun require-number (x)
  (unless (numeric-value-p x) (error "expected a number"))
  (exact-value x))

(defun as-double (n)
  ;; The host's cross-precision FLOAT conversion requires finite values.
  (case (and (typep n 'single-float) (float-special n))
    (:nan (egcl-prim:words-double 0 #x7ff80000))
    (:infinity (egcl-prim:words-double 0 (if (minusp n) #xfff00000 #x7ff00000)))
    (otherwise (float n 1d0))))

(defun as-single (x &optional checked)
  (when (typep x 'single-float) (return-from as-single x))
  ;; The checked cast goes through double. Array constructors can
  ;; round an exact decimal straight to single precision.
  (let* ((value (require-number x))
         (n (if checked (as-double value) value)))
    (cond ((eq (float-special n) :nan) (egcl-prim:bits-single #x7fc00000))
          ((and checked (> (abs n) most-positive-single-float))
           (error 'invalid-argument :format-control "Value out of range for float: ~A"
                                    :format-arguments (list (str x))))
          ;; Array stores round to nearest, including the half-step from
          ;; the largest finite single to the next power of two.
          ((>= (abs n) (- (ash 1 128) (ash 1 103)))
           (egcl-prim:bits-single (if (minusp n) #xff800000 #x7f800000)))
          (t (float n 1f0)))))

(defun narrow-integer (x bits)
  ;; Number.intValue and longValue wrap integers but clamp floating input.
  (let ((n (require-number x)))
    ;; A fixnum already in range is the answer. Wrapping it the general
    ;; way takes several bignum operations when BITS is 64.
    (if (and (typep n 'fixnum)
             (or (> bits 62)
                 (let ((bound (ash 1 (1- bits)))) (<= (- bound) n (1- bound)))))
        n
        (let ((bound (ash 1 (1- bits))))
          (cond ((eq (float-special n) :nan) 0)
                ((floatp n) (truncate (max (- bound) (min (1- bound) n))))
                (t (- (mod (+ (truncate n) bound) (* 2 bound)) bound)))))))

(defun checked-integer (x low high)
  (cond ((characterp x) (char-code x))
        ((eq (float-special x) :nan) 0)
        (t
         ;; A direct double cast checks the bounds before truncation.
         ;; Ratios truncate toward zero first.
         (let ((value (if (floatp x) x (truncate (require-number x)))))
           ;; The maximum long rounds to 2^63 as a double. A JVM
           ;; conversion of that exact double saturates at Long/MAX_VALUE.
           (cond ((and (floatp value) (= high 9223372036854775807)
                       (= value 9223372036854775808d0)) high)
                 ((<= low value high) (truncate value))
                 (t (error "integer overflow")))))))

;; A fixnum is a long. Comparing one with the limits of a long, which are
;; bignums here, costs hundreds of nanoseconds.
(defun checked-long (x)
  (if (typep x 'fixnum) x
      (checked-integer x -9223372036854775808 9223372036854775807)))

(defun small-integer-cast (kind x)
  (let ((bound (ecase kind (:byte 128) (:short 32768) (:int 2147483648))))
    (small-int kind (checked-integer (if (characterp x) (char-code x) x)
                                     (- bound) (1- bound)))))

(defun boxed-int (x)
  ;; The Number overload truncates a boxed float before checking
  ;; the int bounds. The primitive double overload checks first.
  (small-integer-cast :int (if (floatp x) (narrow-integer x 64) x)))

(defun direct-int (x)
  (small-integer-cast :int x))

(defun bit-operand (x)
  (unless (fixed-integer-p x) (error "bit operations require a fixed-width integer"))
  (exact-value x))

(defun bit-combiner (operation)
  (lambda (x y &rest more)
    (let ((value (funcall operation (bit-operand x) (bit-operand y))))
      (dolist (item more value)
        (setf value (funcall operation value (bit-operand item)))))))

(defun bit-distance (n)
  ;; A 64-bit shift uses only the low six bits of the distance.
  (logand 63 (bit-operand n)))

(defun bit-mask-operation (operation)
  (lambda (x n)
    (let ((mask (ash 1 (bit-distance n))))
      (narrow-integer (funcall operation (bit-operand x) mask) 64))))

(defun bit-procedures (bind)
  (funcall bind "bit-not" (lambda (x) (lognot (bit-operand x))))
  (funcall bind "bit-and" (bit-combiner #'logand))
  (funcall bind "bit-or" (bit-combiner #'logior))
  (funcall bind "bit-xor" (bit-combiner #'logxor))
  (funcall bind "bit-and-not" (bit-combiner #'logandc2))
  (funcall bind "bit-clear" (bit-mask-operation #'logandc2))
  (funcall bind "bit-set" (bit-mask-operation #'logior))
  (funcall bind "bit-flip" (bit-mask-operation #'logxor))
  (funcall bind "bit-test" (lambda (x n)
                            (if (logbitp (bit-distance n) (bit-operand x)) :true :false)))
  (funcall bind "bit-shift-left" (lambda (x n)
                                   (narrow-integer (ash (bit-operand x) (bit-distance n)) 64)))
  (funcall bind "bit-shift-right" (lambda (x n) (ash (bit-operand x) (- (bit-distance n)))))
  (funcall bind "unsigned-bit-shift-right"
           (lambda (x n)
             (let ((value (bit-operand x)) (distance (bit-distance n)))
               (if (zerop distance) value (ash (ldb (byte 64 0) value) (- distance)))))))

(defun numeric-extremum (test)
  (lambda (best &rest more)
    (dolist (x more best)
      ;; Preserve the selected operand's type. NaN propagates in either position.
      (unless (or (eq (float-special best) :nan)
                  (and (not (eq (float-special x) :nan)) (numeric-compare test best x)))
        (setf best x)))))

(defun keyed-extremum (strict inclusive)
  (lambda (key best &rest more)
    (when more
      ;; Clojure tests the first pair strictly, then asks whether each
      ;; challenger is at least as good. NaN makes the direction observable.
      (let* ((fn (call-target key)) (score (funcall fn best))
             (second (pop more)) (other (funcall fn second)))
        (unless (numeric-compare strict score other)
          (setf best second score other))
        (dolist (x more)
          (let ((next (funcall fn x)))
            (when (numeric-compare inclusive next score)
              (setf best x score next))))))
    best))

(defvar *draw-lock* (egcl-thread:make-mutex :name "egclj random draws"))
(defvar *draw-state* nil)

(defun random-double (&optional (limit 1))
  ;; Seed on first use so standalone processes do not replay the saved image.
  (let ((scale (float (require-number limit) 1d0)))
    (egcl-thread:with-mutex (*draw-lock*)
      (unless *draw-state* (setf *draw-state* (make-random-state t)))
      (* scale (random 1d0 *draw-state*)))))

(defun random-int (limit)
  (checked-integer (random-double limit) -2147483648 2147483647))

(defun shuffle-values (xs)
  (unless (or (sequential-p xs) (and (pmap-p xs) (pmap-set-p xs)))
    (error "shuffle expects a sequential collection or set"))
  ;; Realize the input before taking the random-state lock. A lazy
  ;; input may itself call rand. Swap only in this private copy.
  (let ((items (coerce (collect-items xs) 'simple-vector)) (out (make-vec)))
    (egcl-thread:with-mutex (*draw-lock*)
      (unless *draw-state* (setf *draw-state* (make-random-state t)))
      (loop for n from (length items) downto 2
            do (rotatef (svref items (1- n)) (svref items (random n *draw-state*)))))
    (loop for item across items do (setf out (conj-one out item)))
    out))

(defun numeric-procedures (bind)
  (bit-procedures bind)
  (funcall bind "rand" #'random-double)
  (funcall bind "rand-int" #'random-int)
  (funcall bind "shuffle" #'shuffle-values)
  (funcall bind "rand-nth" (lambda (xs) (item-at xs (random-int (collection-size xs)))))
  (funcall bind "min" (numeric-extremum #'<))
  (funcall bind "max" (numeric-extremum #'>))
  (funcall bind "min-key" (keyed-extremum #'< #'<=))
  (funcall bind "max-key" (keyed-extremum #'> #'>=))
  (flet ((predicate (name test)
           (funcall bind name (lambda (x) (if (funcall test x) :true :false))))
         (sign-test (name test)
           (funcall bind name
                    (lambda (x)
                      (if (and (not (eq :nan (float-special x)))
                               (funcall test (require-number x)))
                          :true :false)))))
    (predicate "integer?" (lambda (x) (or (integerp x) (small-int-p x) (big-int-p x))))
    (predicate "decimal?" #'decimal-p)
    (predicate "int?" #'fixed-integer-p)
    (predicate "pos-int?" (lambda (x) (and (fixed-integer-p x) (plusp (unbox-small x)))))
    (predicate "neg-int?" (lambda (x) (and (fixed-integer-p x) (minusp (unbox-small x)))))
    (predicate "nat-int?" (lambda (x) (and (fixed-integer-p x) (not (minusp (unbox-small x))))))
    (predicate "rational?" (lambda (x) (or (rationalp x) (small-int-p x) (big-int-p x) (decimal-p x))))
    (predicate "ratio?" (lambda (x) (and (rationalp x) (not (integerp x)))))
    (predicate "float?" #'floatp)
    (predicate "double?" (lambda (x) (typep x 'double-float)))
    (predicate "NaN?" (lambda (x) (eq :nan (float-special (require-number x)))))
    (predicate "infinite?" (lambda (x) (eq :infinity (float-special (require-number x)))))
    (sign-test "zero?" #'zerop)
    (sign-test "pos?" #'plusp)
    (sign-test "neg?" #'minusp))
  (funcall bind "bigint" #'as-big-int)
  (funcall bind "biginteger" #'as-big-integer)
  (funcall bind "numerator" (lambda (x) (ratio-part #'numerator x)))
  (funcall bind "denominator" (lambda (x) (ratio-part #'denominator x)))
  (funcall bind "num" #'num-value)
  (funcall bind "rationalize" #'rationalize-number)
  (funcall bind "bigdec" #'as-decimal)
  (funcall bind "char" (lambda (x)
                         (if (characterp x) x
                             (or (code-char (checked-integer x 0 65535))
                                 (error "unsupported character code")))))
  (funcall bind "byte" (lambda (x) (small-integer-cast :byte x)))
  (funcall bind "short" (lambda (x) (small-integer-cast :short x)))
  (funcall bind "int" #'boxed-int)
  (funcall bind "long" (lambda (x) (checked-long x)))
  (funcall bind "double" (lambda (x) (as-double (require-number x))))
  (funcall bind "float" (lambda (x) (as-single x t))))
