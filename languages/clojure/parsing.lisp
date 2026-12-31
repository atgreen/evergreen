;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun parser-input (x)
  (unless (stringp x)
    (error 'invalid-argument :format-control "Expected string, got ~A"
                             :format-arguments (list (if x (native-class-name (value-class x)) "nil"))))
  x)

(defun long-digit (ch)
  ;; Long.parseLong uses Character.digit on individual UTF-16 units.
  ;; Each decimal block starts at a zero and contains ten digits.
  (let ((code (char-code ch)))
    (if (< code 128) (digit-char-p ch)
        (loop for start in '(#x660 #x6f0 #x7c0 #x966 #x9e6 #xa66 #xae6 #xb66 #xbe6
                              #xc66 #xce6 #xd66 #xde6 #xe50 #xed0 #xf20 #x1040 #x1090
                              #x17e0 #x1810 #x1946 #x19d0 #x1a80 #x1a90 #x1b50 #x1bb0
                              #x1c40 #x1c50 #xa620 #xa8d0 #xa900 #xa9d0 #xa9f0 #xaa50
                              #xabf0 #xff10)
              when (<= 0 (- code start) 9) return (- code start)))))

(defun parse-long-string (text)
  (let* ((end (length text))
         (first (and (plusp end) (char text 0)))
         (start (if (find first "+-") 1 0))
         (negative (eql first #\-))
         (limit (if negative 9223372036854775808 9223372036854775807))
         (n 0))
    (when (< start end)
      (loop for i from start below end for digit = (long-digit (char text i)) do
        (unless digit (return-from parse-long-string nil))
        (setf n (+ (* n 10) digit))
        (when (> n limit) (return-from parse-long-string nil)))
      (if negative (- n) n))))

(defun scaled-double (n base power)
  ;; Bound the exponent before allocating an exact ratio. The runtime
  ;; rounds that ratio directly to binary64, including subnormals.
  (cond ((or (zerop n) (< power (- -1075 (integer-length n)))) 0d0)
        ((> power 1024) (egcl-prim:words-double 0 #x7ff00000))
        (t (float (* n (expt base power)) 1d0))))

(defun unsigned-double (s i end)
  (let* ((hex (and (<= (+ i 2) end) (char= (char s i) #\0) (find (char s (1+ i)) "xX")))
         (radix (if hex 16 10)) (point nil) (digits 0) (kept 0) (sticky nil)
         (n 0) (scale 0) (exp 0))
    (when hex (incf i 2))
    (loop while (< i end) for c = (char s i) for d = (digit-char-p c radix) do
      (cond (d
             (incf digits)
             (when point (decf scale))
             ;; All binary64 rounding midpoints terminate within 1100
             ;; significant digits. Keep one bit for any later residue.
             (cond ((and (zerop kept) (zerop d)))
                   ((< kept 1100) (incf kept) (setf n (+ (* n radix) d)))
                   (t (incf scale) (when (plusp d) (setf sticky t)))))
            ((and (char= c #\.) (not point)) (setf point t))
            (t (return)))
      (incf i))
    (when (zerop digits) (return-from unsigned-double nil))
    (when sticky (setf n (1+ (* n radix))) (decf scale))
    (when hex (setf scale (* scale 4)))
    (cond ((and (< i end) (find (char s i) (if hex "pP" "eE")))
           (incf i)
           (let ((negative (and (< i end) (char= (char s i) #\-))))
             (when (and (< i end) (find (char s i) "+-")) (incf i))
             (when (= i end) (return-from unsigned-double nil))
             (loop while (< i end) for d = (digit-char-p (char s i)) do
               (unless d (return-from unsigned-double nil))
               (when (< exp (+ (* end 4) 2048)) (setf exp (+ (* exp 10) d)))
               (incf i))
             (when negative (setf exp (- exp)))))
          ((or hex (< i end)) (return-from unsigned-double nil)))
    (scaled-double n (if hex 2 10) (+ scale exp))))

(defun parse-double-string (s)
  (let ((i 0) (end (length s)))
    (loop while (and (< i end) (<= (char-code (char s i)) 32)) do (incf i))
    (loop while (and (< i end) (<= (char-code (char s (1- end))) 32)) do (decf end))
    (when (< i end)
      (let ((negative (char= (char s i) #\-)))
        (when (find (char s i) "+-") (incf i))
        (cond ((string= s "NaN" :start1 i :end1 end) (egcl-prim:words-double 0 #x7ff80000))
              ((string= s "Infinity" :start1 i :end1 end)
               (egcl-prim:words-double 0 (if negative #xfff00000 #x7ff00000)))
              (t
               (when (and (< i end) (find (char s (1- end)) "fFdD")) (decf end))
               (let ((value (unsigned-double s i end)))
                 (if (and value negative) (- value) value))))))))

(defun parsing-procedures (bind)
  (funcall bind "parse-boolean" (lambda (x)
                                  (parser-input x)
                                  (cond ((equal x "true") :true) ((equal x "false") :false))))
  (funcall bind "parse-long" (lambda (x) (parse-long-string (parser-input x))))
  (funcall bind "parse-double" (lambda (x) (parse-double-string (parser-input x)))))
