;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(define-condition numeric-error (arithmetic-error)
  ((message :initarg :message :reader numeric-message))
  (:report (lambda (condition out) (write-string (numeric-message condition) out))))

;; Preserve the narrower class for instance? and typed arrays. Arithmetic
;; consumes its integer value and returns an ordinary fixed-width number.
(defstruct (small-int (:constructor small-int (kind value))) kind value)

(defun unbox-small (x)
  (if (small-int-p x) (small-int-value x) x))

;; The host already has unbounded integers and ratios. Retain the N tag
;; even for a small integer and keep a decimal's trailing zeros for print.
(defstruct (big-int (:constructor big-int (value &optional (tagged t)))) value tagged)
(defstruct (decimal (:constructor decimal (coefficient scale))) coefficient scale)

(defun numeric-value-p (x)
  (or (realp x) (small-int-p x) (big-int-p x) (decimal-p x)))

(defun exact-value (x)
  (cond ((small-int-p x) (small-int-value x))
        ((big-int-p x) (big-int-value x))
        ((decimal-p x)
         (when (> (abs (decimal-scale x)) 100000)
           (error "decimal scale too large to materialize"))
         (* (decimal-coefficient x) (expt 10 (- (decimal-scale x)))))
        (t x)))

(defun decimal-parts (text)
  ;; Read the significand directly. Going through a float would lose
  ;; digits before we ever got a chance to construct the decimal.
  (let* ((start (if (and (plusp (length text)) (find (char text 0) "+-")) 1 0))
         (mark (position-if (lambda (c) (find c "Ee")) text))
         (mantissa (subseq text start mark))
         (point (position #\. mantissa))
         (digits (if point (remove #\. mantissa :count 1) mantissa))
         (fraction (if point (- (length mantissa) point 1) 0))
         (exponent (if mark (subseq text (1+ mark)) "0"))
         (exp-start (if (and (plusp (length exponent)) (find (char exponent 0) "+-")) 1 0)))
    (unless (and (plusp (length digits)) (every #'digit-char-p digits)
                 (< exp-start (length exponent))
                 (loop for i from exp-start below (length exponent)
                       always (digit-char-p (char exponent i))))
      (error "invalid decimal ~A" text))
    (let ((scale (- fraction (parse-integer exponent))))
      (unless (typep scale '(signed-byte 32)) (error "decimal scale out of range"))
      (decimal (* (if (char= (char text 0) #\-) -1 1) (parse-integer digits)) scale))))

(defun decimal-string (value)
  (let* ((coefficient (decimal-coefficient value))
         (digits (write-to-string (abs coefficient)))
         (scale (decimal-scale value))
         (point (- (length digits) scale)))
    (with-output-to-string (out)
      (when (minusp coefficient) (write-char #\- out))
      (cond ((or (minusp scale) (< point -5))
             (write-char (char digits 0) out)
             (when (> (length digits) 1)
               (write-char #\. out)
               (write-string digits out :start 1))
             (format out "E~@D" (1- point)))
            ((zerop scale) (write-string digits out))
            ((plusp point)
             (write-string digits out :end point)
             (write-char #\. out)
             (write-string digits out :start point))
            (t (write-string "0." out)
               (loop repeat (- point) do (write-char #\0 out))
               (write-string digits out))))))

(defun ratio-decimal (value)
  ;; A reduced fraction terminates in base ten iff the denominator
  ;; contains no prime factors other than two and five.
  (let ((d (denominator value)) (scale 0))
    (dolist (factor '(2 5))
      (let ((count 0))
        (loop while (zerop (mod d factor)) do (setf d (/ d factor)) (incf count))
        (setf scale (max scale count))))
    (unless (= d 1) (error 'numeric-error :message "non-terminating decimal expansion"))
    (decimal (* value (expt 10 scale)) scale)))

(defun as-decimal (x)
  (cond ((decimal-p x) x)
        ((stringp x) (decimal-parts x))
        ((floatp x) (decimal-parts (str x)))
        ((or (small-int-p x) (big-int-p x)) (decimal (exact-value x) 0))
        ((integerp x) (decimal x 0))
        ((rationalp x) (decimal-result x 0 t))
        (t (error "cannot convert to decimal"))))

(defun as-big-int (x)
  (cond ((big-int-p x) (if (big-int-tagged x) x (big-int (big-int-value x))))
        ((stringp x)
         (let ((start (if (and (plusp (length x)) (find (char x 0) "+-")) 1 0)))
           (unless (and (< start (length x))
                        (loop for i from start below (length x) always (digit-char-p (char x i))))
             (error "invalid big integer"))
           (big-int (parse-integer x))))
        ((floatp x) (as-big-int (as-decimal x)))
        ((numeric-value-p x) (big-int (truncate (exact-value x))))
        (t (error "cannot convert to big integer"))))

;; BigInteger and BigInt share exact arithmetic. Only BigInt prints
;; the N suffix. Ratio accessors return BigInteger even for small parts.
(defun as-big-integer (x)
  (if (and (big-int-p x) (not (big-int-tagged x)))
      x (big-int (big-int-value (as-big-int x)) nil)))

(defun ratio-part (fn x)
  (unless (and (rationalp x) (not (integerp x))) (error "expected a ratio"))
  (big-int (funcall fn x) nil))

(defun num-value (x)
  (unless (or (null x) (numeric-value-p x)) (error "expected a number or nil"))
  x)

(defun rationalize-number (x)
  ;; Use the decimal spelling of the widened float, so 1.1 becomes
  ;; 11/10 rather than the exact fraction stored in its binary bits.
  (when (floatp x)
    (when (float-special x) (error "cannot rationalize non-finite number"))
    (setf x (as-decimal (float x 1d0))))
  (if (decimal-p x)
      (let ((value (exact-value x)))
        (if (integerp value) (big-int value) value))
      (num-value x)))
