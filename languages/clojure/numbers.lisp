;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun fixed-integer-p (x)
  (or (small-int-p x) (and (integerp x) (<= -9223372036854775808 x 9223372036854775807))))

(defun require-number (x)
  (unless (numeric-value-p x) (error "expected a number"))
  (exact-value x))

(defun narrow-integer (x bits)
  ;; Number.intValue and longValue wrap integers but clamp floating input.
  (let* ((bound (ash 1 (1- bits))) (n (require-number x)))
    (cond ((eq (float-special n) :nan) 0)
          ((floatp n) (truncate (max (- bound) (min (1- bound) n))))
          (t (- (mod (+ (truncate n) bound) (* 2 bound)) bound)))))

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

(defun small-integer-cast (kind x)
  (let ((bound (if (eq kind :byte) 128 32768)))
    (small-int kind (checked-integer (if (characterp x) (char-code x) x)
                                     (- bound) (1- bound)))))

(defun numeric-procedures (bind)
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
  (funcall bind "bigdec" #'as-decimal)
  (funcall bind "char" (lambda (x)
                         (if (characterp x) x
                             (or (code-char (checked-integer x 0 65535))
                                 (error "unsupported character code")))))
  (funcall bind "byte" (lambda (x) (small-integer-cast :byte x)))
  (funcall bind "short" (lambda (x) (small-integer-cast :short x)))
  (funcall bind "int" (lambda (x) (checked-integer x -2147483648 2147483647)))
  (funcall bind "long" (lambda (x) (checked-integer x -9223372036854775808 9223372036854775807)))
  (funcall bind "double" (lambda (x) (float (require-number x) 1d0)))
  (funcall bind "float" (lambda (x) (float (require-number x) 1f0))))
