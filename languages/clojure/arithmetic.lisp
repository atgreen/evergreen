;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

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

(defun decimal-operation (op a b)
  (let* ((x (as-decimal a)) (y (as-decimal b))
         (sx (decimal-scale x)) (sy (decimal-scale y))
         (result (funcall op (exact-value x) (exact-value y)))
         (scale (cond ((eq op #'+) (max sx sy))
                      ((eq op #'-) (max sx sy))
                      ((eq op #'*) (+ sx sy))
                      (t (division-scale result (- sx sy))))))
    (decimal (* result (expt 10 scale)) scale)))

(defun numeric-operation (op a b &optional promote)
  (let ((x (require-number a)) (y (require-number b)))
    (cond ((or (floatp x) (floatp y))
           (funcall op (float x 1d0) (float y 1d0)))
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
          ((or (floatp x) (floatp y)) (funcall test (float x 1d0) (float y 1d0)))
          ((or (decimal-p a) (decimal-p b))
           (funcall test (exact-value (as-decimal a)) (exact-value (as-decimal b))))
          (t (funcall test x y)))))

(defun absolute-value (x)
  (cond ((decimal-p x) (decimal (abs (decimal-coefficient x)) (decimal-scale x)))
        ((big-int-p x) (big-int (abs (big-int-value x))))
        ((floatp x) (float-sign 1d0 (float x 1d0)))
        ((eql x -9223372036854775808) x)
        (t (abs (require-number x)))))

(defun float-quotient (x y)
  ;; Truncate the rounded double division. A remainder is computed from
  ;; this quotient, so (rem 1.0 0.1) gives zero.
  (let ((q (/ (float x 1d0) (float y 1d0))))
    (when (float-special q) (error "non-finite quotient"))
    (float (truncate q) 1d0)))

(defun truncated-division (a b remainder-p)
  (let ((x (require-number a)) (y (require-number b)))
    (when (and (not (float-special y)) (zerop y))
      (error 'numeric-error :message "Divide by zero"))
    (cond ((or (floatp x) (floatp y))
           (let ((q (float-quotient x y)))
             (if remainder-p (- (float x 1d0) (* q (float y 1d0))) q)))
          ((or (decimal-p a) (decimal-p b))
           (let* ((left (as-decimal a)) (right (as-decimal b))
                  (q (truncate x y))
                  (scale (division-scale q (- (decimal-scale left) (decimal-scale right))))
                  (result (decimal (* q (expt 10 scale)) scale)))
             (if remainder-p
                 (decimal-operation #'- left (decimal-operation #'* result right))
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
  (funcall bind "inc" (lambda (x) (numeric-operation #'+ x 1)))
  (funcall bind "dec" (lambda (x) (numeric-operation #'- x 1)))
  (funcall bind "inc'" (lambda (x) (numeric-operation #'+ x 1 t)))
  (funcall bind "dec'" (lambda (x) (numeric-operation #'- x 1 t)))
  (funcall bind "+'" (lambda (&optional (x 0) &rest more) (arithmetic-fold #'+ t x more)))
  (funcall bind "*'" (lambda (&optional (x 1) &rest more) (arithmetic-fold #'* t x more)))
  (funcall bind "-'" (lambda (x &rest more)
                       (if more (arithmetic-fold #'- t x more) (numeric-operation #'* -1 x t))))
  (funcall bind "==" (lambda (x &rest more) (compare-values "==" #'= x more))))
