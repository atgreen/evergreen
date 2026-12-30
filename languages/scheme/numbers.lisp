;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defun scheme-rational-p (x)
  (or (rationalp x)
      (and (floatp x) (<= most-negative-double-float x most-positive-double-float))))

(defun scheme-integer-p (x)
  (or (integerp x) (and (floatp x) (scheme-rational-p x) (= x (truncate x)))))

(defun integer-operand (x)
  (unless (scheme-integer-p x) (error "expected an integer"))
  (if (integerp x) x (truncate x)))

(defun with-exactness (n approximate)
  (if approximate (float n 1d0) n))

(defun division-procedure (divide result)
  (lambda (x y)
    ;; Divide the integers before converting either answer to a float.
    ;; This preserves the remainder even for large mixed arguments.
    (multiple-value-bind (q r) (funcall divide (integer-operand x) (integer-operand y))
      (let ((approximate (or (floatp x) (floatp y))))
        (ecase result
          (:quotient (with-exactness q approximate))
          (:remainder (with-exactness r approximate))
          (:both (scheme-values (with-exactness q approximate)
                                (with-exactness r approximate))))))))

(defun simplest-positive (low high)
  ;; Strip matching integer parts. Reciprocation reverses the bounds.
  ;; Stop at the first integer inside the interval, then rebuild the
  ;; continued fraction without consuming a stack frame per term.
  (let ((terms nil))
    (loop for whole = (floor low) do
      (when (<= (ceiling low) high)
        (let ((result (ceiling low)))
          (dolist (term terms) (setf result (+ term (/ result))))
          (return result)))
      (push whole terms)
      (psetf low (/ (- high whole)) high (/ (- low whole))))))

(defun scheme-rationalize (x tolerance)
  (let* ((center (rational x)) (radius (abs (rational tolerance)))
         (magnitude (abs center))
         (fraction (if (<= magnitude radius) 0
                       (simplest-positive (- magnitude radius) (+ magnitude radius)))))
    (with-exactness (if (minusp center) (- fraction) fraction)
                    (or (floatp x) (floatp tolerance)))))

(defun integer-procedures (bind)
  (funcall bind "integer?" (lambda (x) (boolean-value (scheme-integer-p x))))
  (funcall bind "exact-integer?" (lambda (x) (boolean-value (integerp x))))
  (funcall bind "rational?" (lambda (x) (boolean-value (scheme-rational-p x))))
  (funcall bind "odd?" (lambda (x) (boolean-value (oddp (integer-operand x)))))
  (funcall bind "even?" (lambda (x) (boolean-value (evenp (integer-operand x)))))
  (funcall bind "floor/" (division-procedure #'floor :both))
  (funcall bind "floor-quotient" (division-procedure #'floor :quotient))
  (funcall bind "floor-remainder" (division-procedure #'floor :remainder))
  (funcall bind "truncate/" (division-procedure #'truncate :both))
  (funcall bind "truncate-quotient" (division-procedure #'truncate :quotient))
  (funcall bind "truncate-remainder" (division-procedure #'truncate :remainder))
  (funcall bind "quotient" (division-procedure #'truncate :quotient))
  (funcall bind "remainder" (division-procedure #'truncate :remainder))
  (funcall bind "modulo" (division-procedure #'floor :remainder))
  (flet ((combine (fn)
           (lambda (&rest xs)
             (with-exactness (apply fn (mapcar #'integer-operand xs)) (some #'floatp xs))))
         (part (fn)
           (lambda (x) (with-exactness (funcall fn (rational x)) (floatp x))))
         (extreme (fn)
           (lambda (first &rest more)
             (with-exactness (apply fn first more) (or (floatp first) (some #'floatp more))))))
    (funcall bind "gcd" (combine #'gcd))
    (funcall bind "lcm" (combine #'lcm))
    (funcall bind "numerator" (part #'numerator))
    (funcall bind "denominator" (part #'denominator))
    (funcall bind "max" (extreme #'max))
    (funcall bind "min" (extreme #'min)))
  (funcall bind "floor" (lambda (x) (if (floatp x) (ffloor x) (floor x))))
  (funcall bind "ceiling" (lambda (x) (if (floatp x) (fceiling x) (ceiling x))))
  (funcall bind "truncate" (lambda (x) (if (floatp x) (ftruncate x) (truncate x))))
  (funcall bind "round" (lambda (x) (if (floatp x) (fround x) (round x))))
  (funcall bind "rationalize" #'scheme-rationalize))
