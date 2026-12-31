;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Binary operators. Compiled code inlines small integer + and -, and
;;; calls BINARY-OPERATION for everything else.

(defparameter +operator-methods+
  ;; source operator, method, reflected method
  '(("+" "__add__" "__radd__") ("-" "__sub__" "__rsub__") ("*" "__mul__" "__rmul__")
    ("/" "__truediv__" "__rtruediv__") ("//" "__floordiv__" "__rfloordiv__")
    ("%" "__mod__" "__rmod__") ("**" "__pow__" "__rpow__") ("@" "__matmul__" "__rmatmul__")
    ("<<" "__lshift__" "__rlshift__") (">>" "__rshift__" "__rrshift__")
    ("&" "__and__" "__rand__") ("|" "__or__" "__ror__") ("^" "__xor__" "__rxor__")))

(defun inplace-name (method)
  (concatenate 'string "__i" (subseq method 2)))

(defun float-result (thunk sign)
  ;; Floating overflow gives an infinity in Python, not an error.
  (handler-case (funcall thunk)
    (floating-point-overflow () (if (minusp sign) (- +infinity+) +infinity+))
    (division-by-zero (c) (resignal c))
    (arithmetic-error () +nan+)))

(defun int-p (x) (or (integerp x) (eq x :true) (eq x :false)))

(defun check-index (n)
  (cond ((integerp n) n)
        ((eq n :true) 1) ((eq n :false) 0)
        (t (let ((method (and (py-object-p n) (special-method n "__index__"))))
             (if method (call-method method n)
                 (type-fail "'~A' object cannot be interpreted as an integer" (type-name n)))))))

(defun repeat-sequence (seq n)
  (let ((n (max 0 (check-index n))))
    (typecase seq
      (string (with-output-to-string (out) (dotimes (i n) (write-string seq out))))
      (simple-vector (let ((out (make-array (* n (length seq)))))
                       (dotimes (i n out) (replace out seq :start1 (* i (length seq))))))
      ((vector (unsigned-byte 8))
       (let ((out (make-array (* n (length seq)) :element-type '(unsigned-byte 8))))
         (dotimes (i n out) (replace out seq :start1 (* i (length seq))))))
      (py-list (let ((items (py-list-items seq)) (out nil))
                 (dotimes (i n) (loop for x across items do (push x out)))
                 (make-list-from (nreverse out)))))))

(defun sequence-p (x) (or (stringp x) (simple-vector-p x) (py-list-p x) (typep x '(vector (unsigned-byte 8)))))

(defun true-divide (x y)
  (when (zerop y) (py-error "ZeroDivisionError" "division by zero"))
  (if (and (integerp x) (integerp y))
      (let ((q (/ x y)))
        (if (> (abs q) most-positive-double-float)
            (py-error "OverflowError" "integer division result too large for a float")
            (coerce q 'double-float)))
      (float-result (lambda () (/ (float x 1d0) (float y 1d0))) (* (float-sign (float x 1d0)) (float-sign (float y 1d0))))))

(defun float-floor (x y)
  (let ((x (float x 1d0)) (y (float y 1d0)))
    (if (or (nan-p x) (nan-p y) (> (abs x) most-positive-double-float)) +nan+
        (if (> (abs y) most-positive-double-float)
            (if (or (zerop x) (eq (plusp x) (plusp y))) (if (plusp (* x y)) 0d0 (* x y 0d0)) -1d0)
            (ffloor x y)))))

(defun float-mod (x y)
  (let ((x (float x 1d0)) (y (float y 1d0)))
    (cond ((or (nan-p x) (nan-p y) (> (abs x) most-positive-double-float)) +nan+)
          ((> (abs y) most-positive-double-float)
           (if (or (zerop x) (eq (plusp x) (plusp y))) x y))
          (t (let ((r (- x (* y (ffloor x y)))))
               ;; Python gives the result the sign of the divisor.
               (if (zerop r) (* (float-sign y) 0d0) r))))))

(defun power (x y &optional modulus)
  (cond
    (modulus
     (unless (and (int-p x) (int-p y) (int-p modulus))
       (type-fail "pow() 3rd argument not allowed unless all arguments are integers"))
     (let ((x (numeric x)) (y (numeric y)) (m (numeric modulus)))
       (when (zerop m) (py-error "ValueError" "pow() 3rd argument cannot be 0"))
       (when (minusp y)
         (setf x (let ((g (gcd x m)))
                   (unless (= g 1) (py-error "ValueError" "base is not invertible for the given modulus"))
                   (mod-inverse (mod x m) (abs m)))
               y (- y)))
       (let ((result 1) (base (mod x m)))
         (loop while (plusp y) do
           (when (oddp y) (setf result (mod (* result base) m)))
           (setf base (mod (* base base) m) y (ash y -1)))
         (mod result m))))
    ((and (integerp x) (integerp y))
     (cond ((>= y 0) (expt x y))
           ((zerop x) (py-error "ZeroDivisionError" "0.0 cannot be raised to a negative power"))
           (t (coerce (expt x y) 'double-float))))
    (t
     (let ((x (float x 1d0)) (y (if (integerp y) y (float y 1d0))))
       (cond ((and (zerop x) (minusp y))
              (py-error "ZeroDivisionError" "zero to a negative power"))
             ((and (minusp x) (floatp y) (/= y (ffloor y)))
              (py-error "ValueError" "complex results are not supported"))
             ((and (floatp y) (= y (ffloor y)) (< (abs y) (expt 2 53)))
              (handler-case (float (expt (rational x) (truncate y)) 1d0)
                (error () (py-error "OverflowError" "(34, 'Numerical result out of range')"))))
             (t (handler-case (let ((r (expt x y))) (if (complexp r) (realpart r) r))
                  (floating-point-overflow () (py-error "OverflowError" "(34, 'Numerical result out of range')")))))))))

(defun complex-binary (op x y)
  (let ((a (numeric x)) (b (numeric y)))
    (cond ((string= op "+") (complex-result (+ a b)))
          ((string= op "-") (complex-result (- a b)))
          ((string= op "*") (complex-result (* a b)))
          ((string= op "/")
           (when (zerop b) (py-error "ZeroDivisionError" "division by zero"))
           (complex-result (/ a b)))
          ((string= op "**")
           (cond ((zerop b) (complex 1d0 0d0))
                 ((zerop a)
                  (when (or (complexp b) (minusp b))
                    (py-error "ZeroDivisionError" "zero to a negative or complex power"))
                  (complex 0d0 0d0))
                 (t (complex-result (expt (coerce a '(complex double-float)) b)))))
          ((member op '("//" "%") :test #'string=)
           (type-fail "unsupported operand type(s) for ~A: 'complex' and 'complex'" op))
          (t :not-implemented))))

(defun complex-result (z)
  "A Python complex: Lisp gives a real back when it can."
  (if (complexp z)
      (complex (float (realpart z) 1d0) (float (imagpart z) 1d0))
      (complex (float z 1d0) 0d0)))

(defun native-binary (op x y)
  "Compute OP on builtin values, or return :NOT-IMPLEMENTED."
  (when (and (or (complexp x) (complexp y)) (or (complexp x) (number-p x)) (or (complexp y) (number-p y)))
    (return-from native-binary (complex-binary op x y)))
  (let ((nx (number-p x)) (ny (number-p y)))
    (if (and nx ny)
        (let* ((a (numeric x)) (b (numeric y)) (floats (or (floatp a) (floatp b))))
          (macrolet ((guarded (form sign)
                       `(if floats (float-result (lambda () ,form) ,sign) ,form)))
            (cond
              ((string= op "+") (guarded (+ a b) (if (floatp a) (float-sign a) (float-sign (float b 1d0)))))
              ((string= op "-") (guarded (- a b) (if (floatp a) (float-sign a) (- (float-sign (float b 1d0))))))
              ((string= op "*") (guarded (* a b) (* (signum a) (signum b))))
              ((string= op "/") (true-divide a b))
              ((string= op "//")
               (when (zerop b) (py-error "ZeroDivisionError" "division by zero"))
               (if floats (float-floor a b) (floor a b)))
              ((string= op "%")
               (when (zerop b) (py-error "ZeroDivisionError" "division by zero"))
               (if floats (float-mod a b) (mod a b)))
              ((string= op "**") (power a b))
              ((and floats (member op '("<<" ">>" "&" "|" "^") :test #'string=)) :not-implemented)
              ((string= op "<<")
               (when (minusp b) (py-error "ValueError" "negative shift count"))
               (ash a b))
              ((string= op ">>")
               (when (minusp b) (py-error "ValueError" "negative shift count"))
               (ash a (- b)))
              ((string= op "&") (if (and (member x '(:true :false)) (member y '(:true :false))) (bool (logtest a b)) (logand a b)))
              ((string= op "|") (if (and (member x '(:true :false)) (member y '(:true :false))) (bool (/= 0 (logior a b))) (logior a b)))
              ((string= op "^") (if (and (member x '(:true :false)) (member y '(:true :false))) (bool (/= 0 (logxor a b))) (logxor a b)))
              (t :not-implemented))))
        (cond
          ((string= op "+")
           (cond ((and (stringp x) (stringp y)) (concatenate 'string x y))
                 ((and (simple-vector-p x) (simple-vector-p y)) (concatenate 'simple-vector x y))
                 ((and (py-list-p x) (py-list-p y))
                  (make-list-from (concatenate 'list (py-list-items x) (py-list-items y))))
                 ((and (typep x '(vector (unsigned-byte 8))) (typep y '(vector (unsigned-byte 8))))
                  (concatenate '(vector (unsigned-byte 8)) x y))
                 (t :not-implemented)))
          ((string= op "*")
           (cond ((and (sequence-p x) (int-p y)) (repeat-sequence x y))
                 ((and (int-p x) (sequence-p y)) (repeat-sequence y x))
                 (t :not-implemented)))
          ((string= op "%")
           (if (stringp x) (percent-format x y) :not-implemented))
          ((and (py-set-p x) (py-set-p y) (member op '("-" "&" "|" "^") :test #'string=))
           (set-operation op x y))
          ((and (py-dict-p x) (py-dict-p y) (string= op "|"))
           (let ((d (make-dict)))
             (dict-each x (lambda (k v) (dict-set d k v)))
             (dict-each y (lambda (k v) (dict-set d k v)))
             d))
          (t :not-implemented)))))

(defun set-operation (op x y)
  (let ((result (make-set nil (py-set-frozen x))))
    (cond ((string= op "-") (dolist (k (set-items x)) (unless (set-contains y k) (set-add result k))))
          ((string= op "&") (dolist (k (set-items x)) (when (set-contains y k) (set-add result k))))
          ((string= op "|") (dolist (k (set-items x)) (set-add result k))
           (dolist (k (set-items y)) (set-add result k)))
          ((string= op "^") (dolist (k (set-items x)) (unless (set-contains y k) (set-add result k)))
           (dolist (k (set-items y)) (unless (set-contains x k) (set-add result k)))))
    result))

(defun binary-operation (op x y)
  (let ((entry (assoc op +operator-methods+ :test #'string=)))
    (if (or (py-object-p x) (py-object-p y) (py-type-p x) (py-type-p y))
        (let ((answer (rich-binary x y (second entry) (third entry))))
          (if (eq answer :not-implemented)
              ;; Instances of classes derived from builtin types.
              (let ((native (native-binary op (native-value x) (native-value y))))
                (if (eq native :not-implemented) (unsupported op x y) native))
              answer))
        (let ((native (native-binary op x y)))
          (if (eq native :not-implemented) (unsupported op x y) native)))))

(defun rich-binary (x y method reflected)
  ;; Unlike comparison, x + y only tries y.__radd__ when types differ.
  (let* ((tx (py-type-of x)) (ty (py-type-of y))
         (fx (special-method x method)) (fy (and (not (eq tx ty)) (special-method y reflected))))
    (flet ((left () (if fx (call-method fx x y) :not-implemented))
           (right () (if fy (call-method fy y x) :not-implemented)))
      (if (and fy (subtype-p ty tx))
          (let ((r (right))) (if (eq r :not-implemented) (left) r))
          (let ((r (left))) (if (eq r :not-implemented) (right) r))))))

(defun unsupported (op x y)
  (cond
    ((and (string= op "+") (or (stringp x) (simple-vector-p x) (py-list-p x)))
     (type-fail "can only concatenate ~A (not \"~A\") to ~A" (type-name x) (type-name y) (type-name x)))
    ((and (string= op "*") (or (sequence-p x) (sequence-p y)))
     (type-fail "can't multiply sequence by non-int of type '~A'" (type-name (if (sequence-p x) y x))))
    (t
     (type-fail "unsupported operand type(s) for ~A: '~A' and '~A'"
                (if (string= op "**") "** or pow()" op) (type-name x) (type-name y)))))

(defmacro define-integer-operator (name op test form)
  ;; Integer operands skip the general dispatch, which looks up methods.
  `(defun ,name (x y)
     (if (and (integerp x) (integerp y) ,test) ,form (binary-operation ,op x y))))

(define-integer-operator add "+" t (+ x y))
(define-integer-operator subtract "-" t (- x y))
(define-integer-operator multiply "*" t (* x y))
(define-integer-operator modulo "%" (/= y 0) (mod x y))
(define-integer-operator floor-divide "//" (/= y 0) (floor x y))
(define-integer-operator divide "/" (and (/= y 0) (< (integer-length x) 1000) (< (integer-length y) 1000))
  (true-divide x y))
(define-integer-operator py-bit-and "&" t (logand x y))
(define-integer-operator py-bit-or "|" t (logior x y))
(define-integer-operator py-bit-xor "^" t (logxor x y))
(define-integer-operator shift-left "<<" (and (>= y 0) (< y 100000)) (ash x y))
(define-integer-operator shift-right ">>" (>= y 0) (ash x (- y)))

(defun inplace-operation (op x y)
  ;; x += y tries __iadd__ first. A list extends in place.
  (cond ((and (string= op "+") (py-list-p x))
         (iterate y (lambda (item) (list-append x item))) x)
        ((and (string= op "*") (py-list-p x) (int-p y))
         (let ((copy (repeat-sequence x y)))
           (setf (py-list-items x) (py-list-items copy))
           x))
        ((and (py-set-p x) (not (py-set-frozen x)) (py-set-p y) (member op '("|" "&" "-" "^") :test #'string=))
         (let ((result (set-operation op x y)))
           (setf (py-set-dict x) (py-set-dict result))
           x))
        ((and (py-dict-p x) (string= op "|"))
         (update-dict x y) x)
        ((py-object-p x)
         (let* ((entry (assoc op +operator-methods+ :test #'string=))
                (method (special-method x (inplace-name (second entry)))))
           (let ((answer (if method (call-method method x y) :not-implemented)))
             (if (eq answer :not-implemented) (binary-operation op x y) answer))))
        (t (binary-operation op x y))))

(defun update-dict (d other)
  (cond ((py-dict-p other) (dict-each other (lambda (k v) (dict-set d k v))))
        ((py-dict-p (native-value other))
         (dict-each (native-value other) (lambda (k v) (dict-set d k v))))
        ;; Any mapping: an object with keys().
        ((and (not (stringp other)) (not (vectorp other)) (not (py-list-p other))
              (not (eq (lookup-attribute other "keys") +unbound+)))
         (iterate (call-attribute other "keys") (lambda (k) (dict-set d k (get-item other k)))))
        (t (iterate other
                    (lambda (pair)
                      (let ((items (iterate-list pair)))
                        (unless (= (length items) 2)
                          (py-error "ValueError" "dictionary update sequence element has length ~D; 2 is required" (length items)))
                        (dict-set d (first items) (second items)))))))
  nil)

;;; Unary operators

(defun negate (x)
  (cond ((number-p x) (- (numeric x)))
        ((complexp x) (- x))
        ((py-object-p x) (multiple-value-bind (r found) (call-special x "__neg__")
                           (if found r (type-fail "bad operand type for unary -: '~A'" (type-name x)))))
        (t (type-fail "bad operand type for unary -: '~A'" (type-name x)))))

(defun positive (x)
  (cond ((number-p x) (numeric x))
        ((py-object-p x) (multiple-value-bind (r found) (call-special x "__pos__")
                           (if found r (type-fail "bad operand type for unary +: '~A'" (type-name x)))))
        (t (type-fail "bad operand type for unary +: '~A'" (type-name x)))))

(defun invert (x)
  (cond ((int-p x) (lognot (numeric x)))
        ((py-object-p x) (multiple-value-bind (r found) (call-special x "__invert__")
                           (if found r (type-fail "bad operand type for unary ~~: '~A'" (type-name x)))))
        (t (type-fail "bad operand type for unary ~~: '~A'" (type-name x)))))

(defun py-not (x) (if (truthy x) :false :true))

;;; Ordering

(defparameter +comparison-methods+
  '(("<" "__lt__" "__gt__") ("<=" "__le__" "__ge__") (">" "__gt__" "__lt__") (">=" "__ge__" "__le__")))

(defun native-order (x y)
  "Return -1, 0 or 1, or NIL when builtin ordering does not apply."
  (cond ((and (number-p x) (number-p y))
         (let ((a (numeric x)) (b (numeric y)))
           (cond ((or (and (floatp a) (nan-p a)) (and (floatp b) (nan-p b))) :unordered)
                 ((< a b) -1) ((> a b) 1) (t 0))))
        ((and (stringp x) (stringp y))
         (cond ((string< x y) -1) ((string> x y) 1) (t 0)))
        ((and (typep x '(vector (unsigned-byte 8))) (typep y '(vector (unsigned-byte 8))))
         (sequence-order (coerce x 'list) (coerce y 'list)))
        ((and (simple-vector-p x) (simple-vector-p y)) (sequence-order x y))
        ((and (py-list-p x) (py-list-p y)) (sequence-order (py-list-items x) (py-list-items y)))
        (t nil)))

(defun sequence-order (a b)
  (let ((n (min (length a) (length b))))
    (dotimes (i n (cond ((< (length a) (length b)) -1) ((> (length a) (length b)) 1) (t 0)))
      (let ((p (elt a i)) (q (elt b i)))
        (unless (py-eq p q)
          (return (if (truthy (compare "<" p q)) -1 1)))))))

(defun compare (op x y)
  "Python <, <=, > or >=, returning a Python value."
  (let ((order (native-order x y)))
    (cond
      ((eq order :unordered) :false)
      (order
       (bool (cond ((string= op "<") (< order 0)) ((string= op "<=") (<= order 0))
                   ((string= op ">") (> order 0)) (t (>= order 0)))))
      ((and (py-set-p x) (py-set-p y))
       (bool (cond ((string= op "<=") (set-subset-p x y))
                   ((string= op ">=") (set-subset-p y x))
                   ((string= op "<") (and (< (set-count x) (set-count y)) (set-subset-p x y)))
                   (t (and (> (set-count x) (set-count y)) (set-subset-p y x))))))
      (t
       (let* ((entry (assoc op +comparison-methods+ :test #'string=))
              (answer (rich-compare x y (second entry) (third entry))))
         (if (eq answer :not-implemented)
             (type-fail "'~A' not supported between instances of '~A' and '~A'"
                         op (type-name x) (type-name y))
             answer))))))

(defun string-less-p (a b)
  "Order by code point, as Python does."
  (let ((la (length a)) (lb (length b)))
    (dotimes (i (min la lb) (< la lb))
      (let ((x (char-code (char a i))) (y (char-code (char b i))))
        (cond ((< x y) (return t)) ((> x y) (return nil)))))))

(defun less-p (x y)
  (cond ((and (integerp x) (integerp y)) (< x y))
        ((and (stringp x) (stringp y)) (string-less-p x y))
        (t (truthy (compare "<" x y)))))

;;; A stable merge sort of the parallel simple vectors KEYS and ITEMS,
;;; one function per comparison so that none is called through a
;;; closure. REVERSE keeps equal items in their original order too.

(defmacro define-merge-sort (name less)
  `(defun ,name (keys items reverse)
     (let* ((n (length keys)) (keys2 (make-array n)) (items2 (make-array n)))
       (do ((width 1 (* 2 width))) ((>= width n))
         (do ((lo 0 (+ lo (* 2 width)))) ((>= lo n))
           (let* ((mid (min n (+ lo width))) (hi (min n (+ mid width)))
                  (a lo) (b mid) (out lo))
             (loop while (and (< a mid) (< b hi)) do
               (let ((ka (svref keys a)) (kb (svref keys b)))
                 (if (if reverse (,less ka kb) (,less kb ka))
                     (progn (setf (svref keys2 out) kb (svref items2 out) (svref items b)) (incf b))
                     (progn (setf (svref keys2 out) ka (svref items2 out) (svref items a)) (incf a)))
                 (incf out)))
             (loop while (< a mid) do
               (setf (svref keys2 out) (svref keys a) (svref items2 out) (svref items a))
               (incf a) (incf out))
             (loop while (< b hi) do
               (setf (svref keys2 out) (svref keys b) (svref items2 out) (svref items b))
               (incf b) (incf out))))
         (rotatef keys keys2)
         (rotatef items items2))
       items)))

(define-merge-sort sort-by-integers <)
(define-merge-sort sort-by-strings string-less-p)
(define-merge-sort sort-by-order less-p)

(defun equal-op (x y)
  (if (or (py-object-p x) (py-object-p y))
      (let ((answer (rich-compare x y "__eq__" "__eq__")))
        (if (eq answer :not-implemented) (bool (eq x y)) answer))
      (bool (py-eq x y))))

(defun not-equal-op (x y)
  (if (or (py-object-p x) (py-object-p y))
      (let ((answer (rich-compare x y "__ne__" "__ne__")))
        (if (eq answer :not-implemented)
            (let ((eq (rich-compare x y "__eq__" "__eq__")))
              (if (eq eq :not-implemented) (bool (not (eq x y))) (py-not eq)))
            answer))
      (bool (not (py-eq x y)))))

(defun identical (x y)
  ;; Small integers and equal floats are the same object in CPython only
  ;; by accident of caching. EQL keeps fixnums identical, as there.
  (bool (or (eq x y) (and (numberp x) (numberp y) (eql x y)))))

(defun contains (container item)
  (typecase container
    (string (unless (stringp item)
              (type-fail "'in <string>' requires string as left operand, not ~A" (type-name item)))
            (bool (search item container)))
    ;; POSITION-IF, not FIND-IF: the item found may be None, which is NIL.
    (py-list (bool (position-if (lambda (x) (or (eq x item) (py-eq x item))) (py-list-items container))))
    (simple-vector (bool (position-if (lambda (x) (or (eq x item) (py-eq x item))) container)))
    ((vector (unsigned-byte 8))
     (bool (if (integerp item) (find item container)
               (search item container))))
    (py-dict (bool (dict-position container item)))
    (py-set (bool (set-contains container item)))
    (dict-view (let ((d (dict-view-dict container)))
                 (ecase (dict-view-kind container)
                   (:keys (bool (dict-position d item)))
                   (:values (bool (position-if (lambda (v) (or (eq v item) (py-eq v item)))
                                               (iterate-list container))))
                   (:items (bool (and (simple-vector-p item) (= (length item) 2)
                                      (multiple-value-bind (v found) (dict-get d (svref item 0))
                                        (and found (py-eq v (svref item 1))))))))))
    (py-range (bool (and (int-p item)
                         (let* ((n (numeric item)) (start (py-range-start container))
                                (step (py-range-step container)))
                           (and (if (plusp step) (and (>= n start) (< n (py-range-stop container)))
                                    (and (<= n start) (> n (py-range-stop container))))
                                (zerop (mod (- n start) step)))))))
    (t (let ((method (special-method container "__contains__")))
         (if method (truth (call-method method container item))
             (block search
               (iterate container (lambda (x) (when (or (eq x item) (py-eq x item)) (return-from search :true))))
               :false))))))

(defun not-contains (container item) (py-not (contains container item)))

;;; Subscripts and slices

(defun normalize-index (i length kind)
  (let ((i (check-index i)))
    (when (minusp i) (incf i length))
    (unless (< -1 i length) (py-error "IndexError" "~A index out of range" kind))
    i))

(defun slice-indices (slice length)
  ;; CPython's PySlice_AdjustIndices.
  (let* ((step (if (py-slice-step slice) (check-index (py-slice-step slice)) 1)))
    (when (zerop step) (py-error "ValueError" "slice step cannot be zero"))
    (flet ((adjust (value default)
             (if (null value) default
                 (let ((v (check-index value)))
                   (if (minusp v)
                       (max (+ v length) (if (minusp step) -1 0))
                       (min v (if (minusp step) (1- length) length)))))))
      (let ((start (adjust (py-slice-start slice) (if (minusp step) (1- length) 0)))
            (stop (adjust (py-slice-stop slice) (if (minusp step) -1 length))))
        (values start stop step)))))

(defun slice-positions (slice length)
  (multiple-value-bind (start stop step) (slice-indices slice length)
    (if (plusp step)
        (loop for i from start below stop by step collect i)
        (loop for i downfrom start above stop by (- step) collect i))))

(defun get-item (x key)
  ;; A string key is most likely for a dict. See PY-TYPE-OF on test order.
  (when (and (stringp key) (py-dict-p x))
    (let ((i (dict-position x key)))
      (return-from get-item
        (if i (aref (py-dict-values x) i)
            (raise (let ((e (make-exception "KeyError"))) (setf (py-exception-args e) (vector key)) e))))))
  (typecase x
    (py-list (let ((items (py-list-items x)))
               (if (py-slice-p key)
                   (make-list-from (mapcar (lambda (i) (aref items i)) (slice-positions key (length items))))
                   (aref items (normalize-index (sequence-key key "list") (length items) "list")))))
    (simple-vector (if (py-slice-p key)
                       (map 'simple-vector (lambda (i) (svref x i)) (slice-positions key (length x)))
                       (svref x (normalize-index (sequence-key key "tuple") (length x) "tuple"))))
    (string (if (py-slice-p key)
                (map 'string (lambda (i) (char x i)) (slice-positions key (length x)))
                (string (char x (normalize-index (sequence-key key "string") (length x) "string")))))
    ((vector (unsigned-byte 8))
     (if (py-slice-p key)
         (map '(vector (unsigned-byte 8)) (lambda (i) (aref x i)) (slice-positions key (length x)))
         (aref x (normalize-index (sequence-key key "bytes") (length x) "index"))))
    (py-dict (multiple-value-bind (value found) (dict-get x key)
               (if found value (raise (let ((e (make-exception "KeyError"))) (setf (py-exception-args e) (vector key)) e)))))
    (py-range (if (py-slice-p key)
                  (multiple-value-bind (start stop step) (slice-indices key (range-length x))
                    (let ((s (py-range-step x)) (b (py-range-start x)))
                      (py-range (+ b (* start s)) (+ b (* stop s)) (* step s))))
                  (+ (py-range-start x)
                     (* (py-range-step x) (normalize-index (sequence-key key "range") (range-length x) "range object")))))
    (py-type
     (let ((meta (and (py-type-metaclass x) (special-method x "__getitem__"))))
       (if meta
           ;; The metaclass defines subscription of its classes.
           (call-method meta x key)
           (let ((method (type-lookup x "__class_getitem__")))
             (cond ((not (eq method +unbound+)) (py-call (bind-descriptor method nil x) key))
                   ((eq x (builtin-type "type")) (generic-alias x key))
                   ;; A type made in C may define it as a C class method.
                   ((py-type-foreign x)
                    (let ((foreign (foreign-type-attribute x "__class_getitem__")))
                      (if (eq foreign +unbound+)
                          (type-fail "type '~A' is not subscriptable" (py-type-name x))
                          (py-call foreign key))))
                   (t (type-fail "type '~A' is not subscriptable" (py-type-name x))))))))
    (t (let ((method (special-method x "__getitem__")))
         (if method (call-method method x key)
             (type-fail "'~A' object is not subscriptable" (type-name x)))))))

(defun sequence-key (key kind)
  (if (or (int-p key) (and (py-object-p key) (special-method key "__index__"))) key
      (type-fail "~A indices must be integers or slices, not ~A" kind (type-name key))))

(defun set-item (x key value)
  (when (and (stringp key) (py-dict-p x))
    (return-from set-item (dict-set x key value)))
  (typecase x
    (py-list
     (let ((items (py-list-items x)))
       (if (py-slice-p key)
           (let ((new (iterate-list value)))
             (multiple-value-bind (start stop step) (slice-indices key (length items))
               (if (= step 1)
                   (let* ((stop (max start stop)) (old (coerce items 'list)))
                     (setf (py-list-items x)
                           (py-list-items (make-list-from (append (subseq old 0 start) new (nthcdr stop old))))))
                   (let ((positions (slice-positions key (length items))))
                     (unless (= (length positions) (length new))
                       (py-error "ValueError" "attempt to assign sequence of size ~D to extended slice of size ~D"
                                 (length new) (length positions)))
                     (loop for i in positions for v in new do (setf (aref items i) v))))))
           (setf (aref items (normalize-index (sequence-key key "list") (length items) "list assignment")) value))))
    (py-dict (dict-set x key value))
    (t (let ((method (special-method x "__setitem__")))
         (if method (call-method method x key value)
             (type-fail "'~A' object does not support item assignment" (type-name x))))))
  nil)

(defun delete-item (x key)
  (typecase x
    (py-list
     (let* ((items (py-list-items x))
            (doomed (if (py-slice-p key) (slice-positions key (length items))
                        (list (normalize-index (sequence-key key "list") (length items) "list assignment")))))
       (setf (py-list-items x)
             (py-list-items (make-list-from (loop for item across items for i from 0
                                                  unless (member i doomed) collect item))))))
    (py-dict (multiple-value-bind (value found) (dict-delete x key)
               (declare (ignore value))
               (unless found (raise (let ((e (make-exception "KeyError"))) (setf (py-exception-args e) (vector key)) e)))))
    (t (let ((method (special-method x "__delitem__")))
         (if method (call-method method x key)
             (type-fail "'~A' object doesn't support item deletion" (type-name x))))))
  nil)

;;; Unpacking for a, b = ... and a, *rest = ...

(defun unpack (value count)
  (let ((items (if (simple-vector-p value) value (coerce (iterate-list value) 'simple-vector))))
    (cond ((< (length items) count)
           (py-error "ValueError" "not enough values to unpack (expected ~D, got ~D)" count (length items)))
          ((> (length items) count)
           (py-error "ValueError" "too many values to unpack (expected ~D)" count)))
    items))

(defun unpack-star (value before after)
  (let* ((items (coerce (iterate-list value) 'simple-vector)) (n (length items)))
    (when (< n (+ before after))
      (py-error "ValueError" "not enough values to unpack (expected at least ~D, got ~D)" (+ before after) n))
    (concatenate 'simple-vector (subseq items 0 before)
                 (vector (make-list-from (coerce (subseq items before (- n after)) 'list)))
                 (subseq items (- n after)))))
