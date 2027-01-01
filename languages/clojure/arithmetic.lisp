;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defvar *math-context-var*)
(defstruct math-context precision rounding)

(defun new-math-context (precision mode)
  (unless (and (fixed-integer-p precision) (<= 0 (unbox-small precision) 2147483647))
    (error 'invalid-argument :format-control "invalid decimal precision"))
  (let ((rounding (find mode '(:up :down :ceiling :floor :half_up :half_down :half_even :unnecessary)
                        :test #'string=)))
    (unless rounding (error "unknown rounding mode ~A" mode))
    (make-math-context :precision (unbox-small precision) :rounding rounding)))

(defun decimal-order (x)
  ;; Compute floor(log10(abs(x))) exactly, including near powers of ten.
  (let ((estimate (- (length (write-to-string (abs (numerator x))))
                     (length (write-to-string (denominator x))))))
    (if (< (abs x) (expt 10 estimate)) (1- estimate) estimate)))

(defun rounded-coefficient (x mode)
  (ecase mode
    (:unnecessary (error 'numeric-error :message "Rounding necessary"))
    (:ceiling (ceiling x))
    (:floor (floor x))
    (:down (truncate x))
    (:up (* (signum x) (ceiling (abs x))))
    (:half_even (round x))
    (:half_up (* (signum x) (floor (+ (abs x) 1/2))))
    (:half_down (* (signum x) (ceiling (- (abs x) 1/2))))))

(defun division-scale (quotient preferred)
  ;; Exact division uses the preferred scale where possible. For an
  ;; integer quotient, trailing zeros can give a negative scale.
  (cond ((zerop quotient) preferred)
        ((and (integerp quotient) (minusp preferred))
         (loop for value = quotient then (/ value 10)
               for scale downfrom 0
               when (or (= scale preferred) (not (zerop (mod value 10))))
                 return scale))
        (t (max preferred (decimal-scale (ratio-decimal quotient))))))

(defun decimal-result (value preferred &optional division-p integral-p)
  (let* ((ctx (var-value *math-context-var*))
         (precision (if ctx (math-context-precision ctx) 0)))
    (cond ((zerop value) (decimal 0 preferred))
          ((zerop precision)
           (let ((scale (if division-p (division-scale value preferred) preferred)))
             (decimal (* value (expt 10 scale)) scale)))
          (t
           (let* ((scale (- precision 1 (decimal-order value)))
                  (exact (* value (expt 10 preferred))))
             (when (and (>= scale preferred) (integerp exact))
               (return-from decimal-result (decimal exact preferred)))
             (when (> scale 100000) (error "decimal scale too large to materialize"))
             (let ((coefficient (* value (expt 10 scale))))
               (cond ((integerp coefficient)
                      ;; Exact division retains as much of the preferred
                      ;; scale as the precision allows.
                      (loop while (and (> scale preferred) (zerop (mod coefficient 10)))
                            do (decf scale) (setf coefficient (/ coefficient 10))))
                     (integral-p (error 'numeric-error :message "Division impossible"))
                     (t
                      (setf coefficient (rounded-coefficient coefficient (math-context-rounding ctx)))
                      ;; Rounding 9.99 to two digits carries into 10.
                      (when (> (length (write-to-string (abs coefficient))) precision)
                        (decf scale)
                        (setf coefficient (/ coefficient 10)))))
               (decimal coefficient scale)))))))

(defun decimal-operation (op a b)
  ;; Clojure subtracts a decimal by negating it under the active
  ;; context first, then adding it to the left operand.
  (when (and (eq op #'-) (decimal-p b) (var-value *math-context-var*))
    (return-from decimal-operation
      (decimal-operation #'+ a (decimal-result (- (exact-value b)) (decimal-scale b)))))
  (let* ((x (as-decimal a)) (y (as-decimal b))
         (sx (decimal-scale x)) (sy (decimal-scale y))
         (result (funcall op (exact-value x) (exact-value y)))
         (scale (cond ((eq op #'+) (max sx sy))
                      ((eq op #'-) (max sx sy))
                      ((eq op #'*) (+ sx sy))
                      (t (- sx sy)))))
    (decimal-result result scale (eq op #'/))))

(defun numeric-operation (op a b &optional promote)
  (let ((x (require-number a)) (y (require-number b)))
    (cond ((or (floatp x) (floatp y))
           (funcall op (as-double x) (as-double y)))
          ((or (decimal-p a) (decimal-p b)) (decimal-operation op a b))
          (t
           (let ((value (funcall op x y)))
             (cond ((not (integerp value)) value)
                   ((not (and (fixed-integer-p a) (fixed-integer-p b))) (big-int value))
                   ((fixed-integer-p value) value)
                   ((or promote (eq op #'/)) (big-int value))
                   (t (error 'numeric-error :message "integer overflow"))))))))

(defun arithmetic-fold (op promote x more)
  (require-number x)
  (dolist (y more x) (setf x (numeric-operation op x y promote))))

(defun increment (x) (numeric-operation #'+ x 1))
(defun decrement (x) (numeric-operation #'- x 1))

(defun add-numbers (&optional (x 0) &rest more)
  (arithmetic-fold #'+ nil x more))

(defun subtract-numbers (x &rest more)
  (if more (arithmetic-fold #'- nil x more) (numeric-operation #'* -1 x)))

(defun multiply-numbers (&optional (x 1) &rest more)
  (arithmetic-fold #'* nil x more))

(defun divide-numbers (x &rest more)
  (if more (arithmetic-fold #'/ nil x more) (numeric-operation #'/ 1 x)))

(defun numeric-compare (test a b)
  (let ((x (require-number a)) (y (require-number b)))
    (cond ((or (eq (float-special x) :nan) (eq (float-special y) :nan)) nil)
          ((or (floatp x) (floatp y)) (funcall test (as-double x) (as-double y)))
          ((or (decimal-p a) (decimal-p b))
           (funcall test (exact-value (as-decimal a)) (exact-value (as-decimal b))))
          (t (funcall test x y)))))

(defun absolute-value (x)
  (cond ((typep x 'fixnum) (abs x))
        ((decimal-p x)
         (if (var-value *math-context-var*)
             (decimal-result (abs (exact-value x)) (decimal-scale x))
             (decimal (abs (decimal-coefficient x)) (decimal-scale x))))
        ((big-int-p x) (big-int (abs (big-int-value x))))
        ((floatp x) (float-sign 1d0 (as-double x)))
        ((eql x -9223372036854775808) x)
        (t (abs (require-number x)))))

(defun float-quotient (x y)
  ;; Truncate the rounded double division. A remainder is computed from
  ;; this quotient, so (rem 1.0 0.1) gives zero.
  (let ((q (/ (as-double x) (as-double y))))
    (when (float-special q) (error "non-finite quotient"))
    (float (truncate q) 1d0)))

(defun truncated-division (a b remainder-p)
  (let ((x (require-number a)) (y (require-number b)))
    (when (and (not (float-special y)) (zerop y))
      (error 'numeric-error :message "Divide by zero"))
    (cond ((or (floatp x) (floatp y))
           (let ((q (float-quotient x y)))
             (if remainder-p (- (as-double x) (* q (as-double y))) q)))
          ((or (decimal-p a) (decimal-p b))
           (let* ((left (as-decimal a)) (right (as-decimal b))
                  (q (truncate (exact-value left) (exact-value right)))
                  (result (decimal-result q (- (decimal-scale left) (decimal-scale right)) t t)))
             (if remainder-p
                 (let ((scale (max (decimal-scale left)
                                   (+ (decimal-scale result) (decimal-scale right)))))
                   (decimal (* (- (exact-value left) (* q (exact-value right))) (expt 10 scale)) scale))
                 result)))
          (t
           (multiple-value-bind (q r) (truncate x y)
             (let ((value (if remainder-p r q)))
               (cond ((not (integerp value)) value)
                     ((and (fixed-integer-p a) (fixed-integer-p b)) (narrow-integer value 64))
                     (t (big-int value)))))))))

(defun modulo-number (x y)
  (let ((r (truncated-division x y t)))
    (if (or (and (numeric-compare #'< r 0) (numeric-compare #'> y 0))
            (and (numeric-compare #'> r 0) (numeric-compare #'< y 0)))
        (numeric-operation #'+ r y)
        r)))

(defun arithmetic-procedures (bind)
  (funcall bind "abs" #'absolute-value)
  (funcall bind "quot" (lambda (a b) (truncated-division a b nil)))
  (funcall bind "rem" (lambda (a b) (truncated-division a b t)))
  (funcall bind "mod" #'modulo-number)
  (funcall bind "+" #'add-numbers)
  (funcall bind "-" #'subtract-numbers)
  (funcall bind "*" #'multiply-numbers)
  (funcall bind "/" #'divide-numbers)
  (funcall bind "inc" #'increment)
  (funcall bind "dec" #'decrement)
  (funcall bind "inc'" (lambda (x) (numeric-operation #'+ x 1 t)))
  (funcall bind "dec'" (lambda (x) (numeric-operation #'- x 1 t)))
  (funcall bind "+'" (lambda (&optional (x 0) &rest more) (arithmetic-fold #'+ t x more)))
  (funcall bind "*'" (lambda (&optional (x 1) &rest more) (arithmetic-fold #'* t x more)))
  (funcall bind "-'" (lambda (x &rest more)
                       (if more (arithmetic-fold #'- t x more) (numeric-operation #'* -1 x t))))
  (funcall bind "==" (lambda (x &rest more) (compare-values "==" #'= x more))))
