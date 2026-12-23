;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; FORMAT control strings. The front end still compiles its literal
;;; subset to operation lists for %RUN-PLAN. Every control string that
;;; reaches FORMAT at run time is parsed into directives here and
;;; interpreted against an argument cursor. Output normally collects in
;;; a string. Pretty and Gray streams handle layout as we go.
;;; Malformed controls go through %INVALID-FORMAT, like the bootstrap
;;; parser did.

(defstruct (%fd (:constructor %make-fd (char params colon at)) (:copier nil))
  char params colon at
  ;; Nested directives: BODY for ~{ and ~(, CLAUSES for ~[ and ~<.
  body clauses default end-colon end-at overflow name
  ;; ~<prefix~@;...: the prefix is a per-line prefix.
  per-line)

;;; Arguments as a vector and the index of the next one.
(defstruct (%fargs (:constructor %make-fargs (items)) (:copier nil))
  items (pos 0)
  ;; Inside ~<...~:>: each argument is a PPRINT-POP of STATE on STREAM.
  state stream
  ;; A popped argument given back, as ~@[ does after testing it: a
  ;; PPRINT-POP cannot be undone by moving POS.
  back)

(defun %fargs-of (list)
  (unless (listp list) (error 'type-error :datum list :expected-type 'list))
  (%make-fargs (coerce list 'simple-vector)))

;;; Parse CONTROL into a list of strings and %FD directives.
;;; Justification ~<...~> cannot share a control string with the pretty
;;; printer's directives: ~W, ~_, ~I, ~:T and ~<...~:> (CLHS 22.3.5.2).
(defun %fmt-parse (control)
  (let ((items (%fmt-parse-items control)) (justify nil) (pretty nil))
    (labels ((walk (list)
               (dolist (item list)
                 (when (%fd-p item)
                   (case (%fd-char item)
                     (#\< (if (%fd-end-colon item) (setf pretty t) (setf justify t)))
                     ((#\W #\_ #\I) (setf pretty t))
                     (#\T (when (%fd-colon item) (setf pretty t))))
                   (walk (%fd-body item))
                   (dolist (clause (%fd-clauses item)) (walk clause))))))
      (walk items))
    (when (and justify pretty) (%invalid-format control))
    items))

(defun %fmt-parse-items (control)
  ;; The runtime counts parses here, as it did for the bootstrap parser.
  (%text-op 2 control)
  (unless (stringp control) (%invalid-format control))
  (let ((i 0) (n (length control)))
    (labels ((bad () (%invalid-format control))
             (peek () (if (< i n) (char control i) (bad)))
             (next () (prog1 (peek) (setf i (+ i 1))))
             (params ()
               (let ((list nil))
                 (loop
                   (let ((c (peek)) (value nil))
                     (cond ((or (digit-char-p c) (eql c #\+) (eql c #\-))
                            (let ((start i))
                              (setf i (+ i 1))
                              (loop while (and (< i n) (digit-char-p (char control i)))
                                    do (setf i (+ i 1)))
                              (when (and (eql (- i start) 1) (not (digit-char-p c))) (bad))
                              (setf value (parse-integer control :start start :end i))))
                           ((eql c #\') (setf i (+ i 1)) (setf value (next)))
                           ((or (eql c #\v) (eql c #\V)) (setf i (+ i 1)) (setf value :v))
                           ((eql c #\#) (setf i (+ i 1)) (setf value :count)))
                     (push value list)
                     (if (eql (peek) #\,) (setf i (+ i 1)) (return))))
                 (setf list (nreverse list))
                 (if (and (null (cdr list)) (null (car list))) nil list)))
             (directive ()
               (let ((ps (params)) (colon nil) (at nil))
                 (loop (case (peek)
                         (#\: (setf colon t i (+ i 1)))
                         (#\@ (setf at t i (+ i 1)))
                         (otherwise (return))))
                 (let ((fd (%make-fd (next) ps colon at)))
                   (when (eql (%fd-char fd) #\/)
                     (let ((end (position #\/ control :start i)))
                       (unless end (bad))
                       (setf (%fd-name fd) (subseq control i end) i (+ end 1))))
                   fd)))
             (clauses (fd close)
               (let ((all nil) (index 0))
                 (loop
                   (multiple-value-bind (body end) (seq (list #\; close))
                     (unless end (bad))
                     (push body all)
                     (when (eql (%fd-char end) close)
                       (setf (%fd-end-colon fd) (%fd-colon end) (%fd-end-at fd) (%fd-at end))
                       (return))
                     (when (and (eql close #\>) (eql index 0) (%fd-at end))
                       (setf (%fd-per-line fd) t))
                     (when (%fd-colon end)
                       (if (eql close #\]) (setf (%fd-default fd) (+ index 1))
                           (when (eql index 0) (setf (%fd-overflow fd) end))))
                     (setf index (+ index 1))))
                 (setf all (nreverse all))
                 ;; Logical blocks allow directives only in the body.
                 (when (and (eql close #\>) (%fd-end-colon fd) (cdr all))
                   (when (cdddr all) (bad))
                   (dolist (item (first all)) (unless (stringp item) (bad)))
                   (dolist (item (third all)) (unless (stringp item) (bad))))
                 (setf (%fd-clauses fd) all)))
             (seq (closers)
               (let ((items nil))
                 (loop
                   (let ((start i))
                     (loop while (and (< i n) (not (eql (char control i) #\~))) do (setf i (+ i 1)))
                     (when (> i start) (push (subseq control start i) items)))
                   (when (>= i n) (return (values (nreverse items) nil)))
                   (setf i (+ i 1))
                   (let* ((fd (directive)) (c (%fd-char fd)))
                     (cond ((member c closers) (return (values (nreverse items) fd)))
                           ((eql c #\Newline)
                            ;; Even an ignored newline makes ~{...~} nonempty.
                            (push (if (%fd-at fd) (string #\Newline) "") items)
                            (unless (%fd-colon fd)
                              (loop while (and (< i n) (member (char control i) '(#\Space #\Tab)))
                                    do (setf i (+ i 1)))))
                           ((eql c #\[) (clauses fd #\]) (push fd items))
                           ((eql c #\<) (clauses fd #\>) (push fd items))
                           ((or (eql c #\{) (eql c #\())
                            (multiple-value-bind (body end) (seq (list (if (eql c #\{) #\} #\))))
                              (unless end (bad))
                              (setf (%fd-body fd) body (%fd-end-colon fd) (%fd-colon end)))
                            (push fd items))
                           ((member c '(#\] #\} #\) #\> #\;)) (bad))
                           (t (setf (%fd-char fd) (char-upcase c)) (push fd items))))))))
      (values (seq nil)))))

;;; Output buffer with column tracking.
(defun %fmt-buffer () (make-array 64 :element-type 'character :adjustable t :fill-pointer 0))

(defun %fmt-write (out text)
  ;; OUT is FORMAT's string buffer or a stream it writes into directly.
  (if (stringp out)
      (dotimes (i (length text)) (vector-push-extend (char text i) out))
      (%send out text)))

(defun %fmt-char (out c)
  (if (stringp out) (vector-push-extend c out) (%send out (string c))))

;;; FORMAT's own buffer starts at the destination's column.
(declaim (special *%fmt-origin*))
(defun %fmt-column (out)
  (if (stringp out)
      (let ((newline (position #\Newline out :from-end t)))
        (cond (newline (- (length out) newline 1))
              ((and (boundp '*%fmt-origin*) (eq (car *%fmt-origin*) out))
               ;; Find the destination's column only when it is needed.
               (let ((origin (cdr *%fmt-origin*)))
                 (unless (integerp origin)
                   (setf origin (or (and origin (%destination-column origin)) 0)
                         (cdr *%fmt-origin*) origin))
                 (+ origin (length out))))
              (t (length out))))
      (or (%stream-output-column out) 0)))

(defun %fmt-repeat (out c count)
  (if (stringp out)
      (dotimes (i count) (vector-push-extend c out))
      (when (plusp count) (%send out (make-string count :initial-element c)))))

;;; A pretty stream FORMAT writes into directly.
(defun %fmt-pretty-p (out) (and (not (stringp out)) (%pretty-stream-p out)))

(declaim (special *print-base* *print-escape* *read-default-float-format* *print-pretty*
                  *%pp-start-column*))
;;; The argument source of the innermost ~:{ while its body runs.
(declaim (special *fmt-sublists*))

;;; Interpretation. CONTROL is kept only for error reports.
(defun %fmt-next (args control)
  (let ((back (%fargs-back args)))
    (when back
      (setf (%fargs-back args) nil (%fargs-pos args) (+ (%fargs-pos args) 1))
      (return-from %fmt-next (car back))))
  (when (%fargs-state args)
    (multiple-value-bind (x done) (%pp-pop (%fargs-state args) (%fargs-stream args))
      ;; The block ends here, not just an enclosing ~{ iteration.
      (when done (throw '%pp-block-end nil))
      ;; Count pops, so ~{ sees that its body consumed an argument.
      (setf (%fargs-pos args) (+ (%fargs-pos args) 1))
      (return-from %fmt-next x)))
  (let ((pos (%fargs-pos args)) (items (%fargs-items args)))
    (unless (< pos (length items)) (%invalid-format control))
    (setf (%fargs-pos args) (+ pos 1))
    (svref items pos)))

(defun %fmt-remaining (args)
  (if (%fargs-state args)
      (if (%pp-exhausted-p (%fargs-state args)) 0 1)
      (- (length (%fargs-items args)) (%fargs-pos args))))

(defun %fmt-param (fd k default args control)
  (let ((value (nth k (%fd-params fd))))
    (cond ((eq value :v) (let ((v (%fmt-next args control))) (if (null v) default v)))
          ((eq value :count) (%fmt-remaining args))
          ((null value) default)
          (t value))))

(defun %fmt-pad (out text mincol colinc minpad padchar left)
  (let* ((len (length text)) (pad minpad))
    (when (< (+ len pad) mincol)
      (let ((step (if (plusp colinc) colinc 1)))
        (loop while (< (+ len pad) mincol) do (setf pad (+ pad step)))))
    (unless left (%fmt-write out text))
    (%fmt-repeat out padchar pad)
    (when left (%fmt-write out text))))

;;; Digits of an integer with optional comma grouping and sign.
(defun %fmt-integer-text (value base colon at commachar interval)
  (let* ((text (%integer-text value base))
         (negative (and (plusp (length text)) (eql (char text 0) #\-)))
         (digits (if negative (subseq text 1) text)))
    (when colon
      (let ((grouped nil) (count 0))
        (loop for i from (- (length digits) 1) downto 0 do
          (when (and (plusp count) (eql (mod count interval) 0)) (push commachar grouped))
          (push (char digits i) grouped)
          (setf count (+ count 1)))
        (setf digits (coerce grouped 'string))))
    (concatenate 'string (cond (negative "-") (at "+") (t "")) digits)))

(defun %fmt-integer (out fd args control base first)
  ;; FIRST is the index of MINCOL, after ~nR's radix parameter.
  (let* ((mincol (%fmt-param fd first 0 args control))
         (padchar (%fmt-param fd (+ first 1) #\Space args control))
         (commachar (%fmt-param fd (+ first 2) #\, args control))
         (interval (%fmt-param fd (+ first 3) 3 args control))
         (arg (%fmt-next args control)))
    (if (integerp arg)
        (%fmt-pad out (%fmt-integer-text arg base (%fd-colon fd) (%fd-at fd)
                                         commachar interval)
                  mincol 1 0 padchar t)
        (let ((*print-base* base) (*print-radix* nil))
          (%fmt-write out (%object-text arg nil base control))))))

;;; English numbers for ~R and ~:R.
(defun %fmt-small-cardinal (n)
  (nth n '("zero" "one" "two" "three" "four" "five" "six" "seven" "eight" "nine" "ten"
           "eleven" "twelve" "thirteen" "fourteen" "fifteen" "sixteen" "seventeen"
           "eighteen" "nineteen")))

(defun %fmt-below-thousand (n)
  (let ((hundreds (floor n 100)) (rest (mod n 100)) (parts nil))
    (when (plusp hundreds)
      (push (concatenate 'string (%fmt-small-cardinal hundreds) " hundred") parts))
    (when (plusp rest)
      (push (if (< rest 20)
                (%fmt-small-cardinal rest)
                (let ((tens (nth (- (floor rest 10) 2)
                                 '("twenty" "thirty" "forty" "fifty" "sixty" "seventy" "eighty" "ninety"))))
                  (if (zerop (mod rest 10)) tens
                      (concatenate 'string tens "-" (%fmt-small-cardinal (mod rest 10))))))
            parts))
    (%fmt-join (nreverse parts))))

(defun %fmt-join (words)
  (with-output-to-string (s)
    (loop for (word . more) on words do
      (write-string word s)
      (when more (write-char #\Space s)))))

(defun %fmt-cardinal (n)
  (cond ((zerop n) "zero")
        ((minusp n) (concatenate 'string "negative " (%fmt-cardinal (- n))))
        (t (let ((scales '("" " thousand" " million" " billion" " trillion" " quadrillion"
                           " quintillion"))
                 (parts nil))
             (loop while (plusp n) do
               (let ((group (mod n 1000)))
                 (when (plusp group)
                   (push (concatenate 'string (%fmt-below-thousand group) (car scales)) parts)))
               (setf n (floor n 1000) scales (cdr scales)))
             (%fmt-join parts)))))

(defun %fmt-ordinal (n)
  (let* ((text (%fmt-cardinal n))
         (cut (max (or (position #\Space text :from-end t) -1)
                   (or (position #\- text :from-end t) -1)))
         (head (subseq text 0 (+ cut 1))) (word (subseq text (+ cut 1)))
         (special (assoc word '(("one" . "first") ("two" . "second") ("three" . "third")
                                ("five" . "fifth") ("eight" . "eighth") ("nine" . "ninth")
                                ("twelve" . "twelfth"))
                         :test (lambda (a b) (string= a b)))))
    (concatenate 'string head
                 (cond (special (cdr special))
                       ((eql (char word (- (length word) 1)) #\y)
                        (concatenate 'string (subseq word 0 (- (length word) 1)) "ieth"))
                       (t (concatenate 'string word "th"))))))

(defun %fmt-roman (n old control)
  (unless (and (integerp n) (< 0 n (if old 5000 4000))) (%invalid-format control))
  (with-output-to-string (s)
    (loop for (value . text) in (if old
                                    '((1000 . "M") (500 . "D") (100 . "C") (50 . "L") (10 . "X") (5 . "V") (1 . "I"))
                                    '((1000 . "M") (900 . "CM") (500 . "D") (400 . "CD") (100 . "C") (90 . "XC")
                                      (50 . "L") (40 . "XL") (10 . "X") (9 . "IX") (5 . "V") (4 . "IV") (1 . "I")))
          do (loop while (>= n value) do (write-string text s) (setf n (- n value))))))

;;; Decimal digits of a float: |X| = 0.DIGITS * 10^POINT, using the same
;;; shortest digits as the printer. Keep the decoded sign for signed zero.
(defun %fmt-float-digits (x)
  (multiple-value-bind (m e sign) (integer-decode-float x)
    (if (zerop m)
        (values "0" 1 sign)
        (let* ((double (typep x 'double-float))
               (narrower (and (eql m (if double 4503599627370496 8388608))
                              (> e (if double -1074 -149)))))
          (multiple-value-bind (digits scale) (%float-significand m e narrower)
            (values digits (+ (length digits) scale) sign))))))

;;; Round DIGITS with POINT integer digits to FRACTION digits after the
;;; point. Return the integer and fraction strings.
(defun %fmt-fixed (digits point fraction)
  (let* ((int (cond ((<= point 0) "")
                    ((>= point (length digits))
                     (concatenate 'string digits (make-string (- point (length digits)) :initial-element #\0)))
                    (t (subseq digits 0 point))))
         (frac (cond ((< point 0) (concatenate 'string (make-string (- point) :initial-element #\0) digits))
                     ((>= point (length digits)) "")
                     (t (subseq digits point))))
         (all (concatenate 'string int frac))
         (dot (length int)))
    (when fraction
      (let ((keep (+ dot fraction)))
        (if (< keep (length all))
            (let ((up (and (>= keep 0) (char>= (char all keep) #\5)))
                  (kept (if (>= keep 0) (subseq all 0 keep) "")))
              (when (< keep 0) (setf kept "" up nil))
              (when up
                (let ((chars (coerce kept 'list)) (carry t) (result nil))
                  (dolist (c (reverse chars))
                    (if carry
                        (if (eql c #\9) (push #\0 result)
                            (progn (push (code-char (+ (char-code c) 1)) result) (setf carry nil)))
                        (push c result)))
                  (when carry (push #\1 result) (setf dot (+ dot 1)))
                  (setf kept (coerce result 'string))))
              (setf all kept))
            (setf all (concatenate 'string all (make-string (- keep (length all)) :initial-element #\0))))))
    (values (subseq all 0 (min dot (length all))) (subseq all (min dot (length all))))))

(defun %fmt-float-arg (arg)
  (cond ((floatp arg) arg) ((rationalp arg) (float arg 1.0)) (t nil)))

(defun %fmt-shortest-fixed (digits point sign)
  ;; No width or fractional precision was requested. The shortest
  ;; digits already have the right rounding. Reserve at least one
  ;; character on each side of the point, including for signed zero.
  (let* ((n (length digits))
         (dot (+ (length sign) (max point 1)))
         (start (- dot point))
         (text (make-string (+ dot 1 (max 1 (- n point))) :initial-element #\0)))
    (when (plusp (length sign)) (setf (char text 0) (char sign 0)))
    (setf (char text dot) #\.)
    (dotimes (i n text)
      (setf (char text (+ start i (if (< i point) 0 1))) (char digits i)))))

(defun %fmt-fixed-text (x w d k at)
  (multiple-value-bind (digits point polarity) (%fmt-float-digits x)
    (setf point (+ point (or k 0)))
    (let* ((sign (cond ((minusp polarity) "-") (at "+") (t "")))
           (shortest (max 1 (- (length digits) (max point 0))))
           (fit (and (null d) w)))
      (when (and (null w) (null d))
        (return-from %fmt-fixed-text (%fmt-shortest-fixed digits point sign)))
      (when fit
        ;; A fraction's leading zero is optional, so it takes no column.
        (setf d (max 0 (min shortest (- w (length sign) 1 (max point 0))))))
      (multiple-value-bind (int frac) (%fmt-fixed digits point d)
        ;; Fitted to the width, rounding can leave trailing zeros: the
        ;; shortest digits are wanted, so drop them (#533).
        (when (and fit (plusp d))
          (setf frac (string-right-trim "0" frac)))
        (when (and (or fit (null d)) (zerop (length frac))) (setf frac "0"))
        (let ((text (concatenate 'string sign (if (zerop (length int)) "0" int) "." frac)))
          ;; Drop the leading zero when the width requires it.
          (when (and w (> (length text) w) (zerop (length int)) (plusp (length frac)))
            (setf text (concatenate 'string sign "." frac)))
          text)))))

(defun %fmt-float-fixed (out fd args control)
  (let* ((w (%fmt-param fd 0 nil args control)) (d (%fmt-param fd 1 nil args control))
         (k (%fmt-param fd 2 nil args control)) (ovf (%fmt-param fd 3 nil args control))
         (pad (%fmt-param fd 4 #\Space args control))
         (arg (%fmt-next args control)) (x (%fmt-float-arg arg)))
    (if (null x)
        (%fmt-pad out (%object-text arg nil 10 control) (or w 0) 1 0 #\Space t)
        (let ((text (%fmt-fixed-text x w d k (%fd-at fd))))
          (if (and w ovf (> (length text) w))
              (%fmt-repeat out ovf w)
              (%fmt-pad out text (or w 0) 1 0 pad t))))))

(defun %fmt-exponent-char (x)
  (if (typep x (if (member *read-default-float-format* '(double-float long-float))
                    'double-float 'single-float))
      #\e
      (if (typep x 'double-float) #\d #\f)))

(defun %fmt-significant-digits (x point count)
  ;; Round the binary value once. Rounding the shortest decimal a
  ;; second time can move a value just below a midpoint onto the tie.
  (multiple-value-bind (m e) (integer-decode-float x)
    (let* ((scale (- count point))
           (num (ash (* m (expt 10 (max 0 scale))) (max 0 e)))
           (den (ash (expt 10 (max 0 (- scale))) (max 0 (- e)))))
      (multiple-value-bind (q r) (truncate num den)
        (when (>= (* 2 r) den) (incf q))
        (let ((digits (%integer-text q 10)))
          (if (> (length digits) count)
              (values (subseq digits 0 count) 1)
              (values digits 0)))))))

(defun %fmt-exponential-text (x w d e k expchar at)
  (multiple-value-bind (digits point polarity) (%fmt-float-digits x)
    (let* ((k (or k 1))
           (sign (cond ((minusp polarity) "-") (at "+") (t "")))
           (exponent (if (zerop x) 0 (- point k)))
           (fraction (if d (if (plusp k) (+ (- d k) 1) d)
                         (max 1 (- (length digits) k)))))
      (when (and w (null d))
        (let ((places (- w (length sign) (max k 1) 3
                         (max (or e 0) (length (%integer-text (abs exponent) 10))))))
          (setf fraction (max 0 (- 1 k) (min places fraction)))))
      (when (and (not (zerop x)) (plusp (+ k fraction))
                 (or d (< (+ k fraction) (length digits))))
        (multiple-value-bind (rounded carry) (%fmt-significant-digits x point (+ k fraction))
          (setf digits rounded)
          (incf exponent carry)))
      (multiple-value-bind (int frac) (%fmt-fixed digits k fraction)
        (when (and (null d) (plusp fraction))
          (setf frac (string-right-trim "0" frac))
          (when (zerop (length frac)) (setf frac "0")))
        (let* ((etext (%integer-text (abs exponent) 10))
               (etext (if (and e (< (length etext) e))
                          (concatenate 'string (make-string (- e (length etext)) :initial-element #\0) etext)
                          etext)))
          (concatenate 'string sign (if (zerop (length int)) "0" int) "." frac
                       (string (or expchar (%fmt-exponent-char x)))
                       (if (minusp exponent) "-" "+") etext))))))

(defun %fmt-float-exponential (out fd args control)
  (let* ((w (%fmt-param fd 0 nil args control)) (d (%fmt-param fd 1 nil args control))
         (e (%fmt-param fd 2 nil args control)) (k (%fmt-param fd 3 nil args control))
         (ovf (%fmt-param fd 4 nil args control)) (pad (%fmt-param fd 5 #\Space args control))
         (expchar (%fmt-param fd 6 nil args control))
         (arg (%fmt-next args control)) (x (%fmt-float-arg arg)))
    (if (null x)
        (%fmt-pad out (%object-text arg nil 10 control) (or w 0) 1 0 #\Space t)
        (let ((text (%fmt-exponential-text x w d e k expchar (%fd-at fd))))
          (if (and w ovf (> (length text) w))
              (%fmt-repeat out ovf w)
              (%fmt-pad out text (or w 0) 1 0 pad t))))))

(defun %fmt-float-general (out fd args control)
  (let* ((w (%fmt-param fd 0 nil args control)) (d (%fmt-param fd 1 nil args control))
         (e (%fmt-param fd 2 nil args control)) (k (%fmt-param fd 3 nil args control))
         (ovf (%fmt-param fd 4 nil args control)) (pad (%fmt-param fd 5 #\Space args control))
         (expchar (%fmt-param fd 6 nil args control))
         (arg (%fmt-next args control)) (x (%fmt-float-arg arg)))
    (if (null x)
        (%fmt-pad out (%object-text arg nil 10 control) (or w 0) 1 0 #\Space t)
        (multiple-value-bind (digits point) (%fmt-float-digits x)
          (let* ((n (if (zerop x) 0 point))
                 (ee (if e (+ e 2) 4))
                 (ww (and w (- w ee)))
                 (d (or d (max (length digits) (min n 7))))
                 (dd (- d n)))
            (if (<= 0 dd d)
                (let ((text (%fmt-fixed-text x ww dd nil (%fd-at fd))))
                  (if (and ww ovf (> (length text) ww))
                      (%fmt-repeat out ovf w)
                      (progn (%fmt-pad out text (or ww 0) 1 0 pad t) (%fmt-repeat out #\Space ee))))
                (let ((text (%fmt-exponential-text x w d e k expchar (%fd-at fd))))
                  (%fmt-pad out text (or w 0) 1 0 pad t))))))))

(defun %fmt-dollars (out fd args control)
  (let* ((d (%fmt-param fd 0 2 args control)) (n (%fmt-param fd 1 1 args control))
         (w (%fmt-param fd 2 0 args control)) (pad (%fmt-param fd 3 #\Space args control))
         (arg (%fmt-next args control)) (x (%fmt-float-arg arg)))
    (if (null x)
        (%fmt-pad out (%object-text arg nil 10 control) w 1 0 #\Space t)
        (multiple-value-bind (digits point polarity) (%fmt-float-digits x)
          (multiple-value-bind (int frac) (%fmt-fixed digits point d)
            (let* ((sign (cond ((minusp polarity) "-") ((%fd-at fd) "+") (t "")))
                   (int (if (< (length int) n)
                            (concatenate 'string (make-string (- n (length int)) :initial-element #\0) int)
                            int))
                   (body (concatenate 'string int "." frac))
                   (room (- w (length sign) (length body))))
              (if (%fd-colon fd)
                  (progn (%fmt-write out sign) (%fmt-repeat out pad (max room 0)) (%fmt-write out body))
                  (progn (%fmt-repeat out pad (max room 0)) (%fmt-write out sign) (%fmt-write out body)))))))))

(defun %fmt-char-text (c colon at)
  (cond ((and colon (or (not (graphic-char-p c)) (eql c #\Space)))
         (let ((name (char-name c))) (if name (string-capitalize name) (string c))))
        ((and at (not colon)) (%object-text c t 10 nil))
        (t (string c))))

(defun %fmt-case (text fd)
  (cond ((and (%fd-colon fd) (%fd-at fd)) (string-upcase text))
        ((%fd-colon fd) (string-capitalize text))
        ((%fd-at fd)
         (let* ((lower (string-downcase text))
                (first (position-if (lambda (c) (alpha-char-p c)) lower)))
           (when first (setf (char lower first) (char-upcase (char lower first))))
           lower))
        (t (string-downcase text))))

(defun %fmt-escape-p (fd args control)
  (let ((a (%fmt-param fd 0 nil args control)) (b (%fmt-param fd 1 nil args control))
        (c (%fmt-param fd 2 nil args control)))
    (cond (c (<= a b c)) (b (eql a b)) (a (eql a 0))
          ;; A NIL argument to V omits the parameter. Test exhaustion
          ;; after consuming that argument, as for parameterless ~^.
          (t (zerop (%fmt-remaining
                      (if (and (%fd-colon fd) (boundp '*fmt-sublists*) *fmt-sublists*)
                          *fmt-sublists* args)))))))

(defun %fmt-call-user (out fd args control)
  (let* ((name (%fd-name fd))
         (colon (position #\: name))
         (package (if colon (find-package (string-upcase (subseq name 0 colon))) (find-package "COMMON-LISP-USER")))
         ;; Only the package delimiter is syntax. Further colons belong
         ;; to the name of the user-defined directive.
         (start (if colon (1+ colon) 0))
         (symbol-name (string-upcase
                       (subseq name (if (and colon (< start (length name))
                                              (eql (char name start) #\:))
                                         (1+ start) start))))
         (symbol (and package (find-symbol symbol-name package)))
         (params (loop for k below (length (%fd-params fd)) collect (%fmt-param fd k nil args control)))
         (arg (%fmt-next args control)))
    (unless symbol (%invalid-format control))
    (if (stringp out)
        (let ((stream (make-string-output-stream)) (*%pp-start-column* (%fmt-column out)))
          (apply symbol stream arg (%fd-colon fd) (%fd-at fd) params)
          (%fmt-write out (get-output-stream-string stream)))
        ;; Into a pretty stream directly, so its blocks nest in ours.
        (apply symbol out arg (%fd-colon fd) (%fd-at fd) params))))

(defun %fmt-tab (out section relative colnum colinc)
  (when (%fmt-pretty-p out)
    (return-from %fmt-tab
      (%pprint-tab (if section
                       (if relative :section-relative :section)
                       (if relative :line-relative :line))
                   colnum colinc out)))
  ;; The other direct destination is a Gray stream. Let it implement
  ;; absolute tabs even when it cannot report its current column.
  (let* ((gray (not (stringp out)))
         (col (if gray (%gray :line-column out) (%fmt-column out)))
         (target (cond (relative
                        (let ((now (+ (or col 0) colnum)))
                          (if (and col (plusp colinc))
                              (+ now (mod (- now) colinc))
                              now)))
                       ((or (null col) (< col colnum)) colnum)
                       ((plusp colinc) (+ col (- colinc (mod (- col colnum) colinc)))))))
    (when (and target (or (null col) (> target col)))
      (unless (and gray (or col (not relative)) (%gray :advance-to-column out target))
        (%fmt-repeat out #\Space (cond (col (- target col)) (relative colnum) (t 2)))))))

(defun %fmt-indirect (args control)
  (let ((inner (%fmt-next args control)))
    (cond ((functionp inner) inner)
          ((stringp inner) (%fmt-parse inner))
          (t (%invalid-format control)))))

;;; A formatter returns its unused arguments. Advance the caller's cursor
;;; only by the number consumed, including inside ~@{ and ~@?.
(defun %fmt-run-function (fn args out control)
  (let* ((state (%fargs-state args))
         (values (if state
                     (append (%fargs-back args) (%pp-state-rest state))
                     (loop for i from (%fargs-pos args) below (length (%fargs-items args))
                           collect (svref (%fargs-items args) i))))
         (count (length values))
         (rest (if (stringp out)
                   (let* ((stream (make-string-output-stream))
                          (*%pp-start-column* (%fmt-column out))
                          (unused (apply fn stream values)))
                     (%fmt-write out (get-output-stream-string stream))
                     unused)
                   (apply fn out values)))
         (used (- count (length rest))))
    (when (minusp used) (%invalid-format control))
    (if state
        (dotimes (i used) (%fmt-next args control))
        (incf (%fargs-pos args) used))))

;;; Run ITEMS. ~^ throws %FORMAT-UP to the innermost iteration or the
;;; whole control. FRESH is the destination's line state for ~& before
;;; anything is written.
(defun %fmt-run (items args out control fresh)
  (when (functionp items)
    (return-from %fmt-run (%fmt-run-function items args out control)))
  (dolist (item items)
    (cond ((stringp item) (%fmt-write out item))
          ((eq item :%fill) (when (%fmt-pretty-p out) (%pprint-newline :fill out)))
          (t (%fmt-directive item args out control fresh)))))

(defun %fmt-directive (fd args out control fresh)
  (let ((c (%fd-char fd)))
    (case c
      ((#\A #\S #\W)
       (let* ((mincol (%fmt-param fd 0 0 args control))
              (colinc (%fmt-param fd 1 1 args control))
              (minpad (%fmt-param fd 2 0 args control))
              (padchar (%fmt-param fd 3 #\Space args control))
              (arg (%fmt-next args control))
              (escape (if (eql c #\W) *print-escape* (not (eql c #\A))))
              (plain (and (eql c #\W) (not (%fd-colon fd)) (not (%fd-at fd))))
              (text (cond ((and (null arg) (%fd-colon fd) (not (eql c #\W))) "()")
                          ;; Pretty printing: straight into OUT when nothing pads it.
                          ((and (or plain (null (%fd-params fd)))
                                (%pp-dispatch-into out arg escape (%fmt-column out)))
                           nil)
                          ((and *print-pretty* (%pp-dispatch-function arg))
                           (let ((buffer (%fmt-buffer)))
                             (%pp-dispatch-into buffer arg escape (%fmt-column out))
                             (coerce buffer 'simple-string)))
                          (t (%object-text arg escape *print-base* control *print-radix*)))))
         (cond ((null text))
               ((eql c #\W)
              (%fmt-write out text))
               (t (%fmt-pad out text mincol colinc minpad padchar (%fd-at fd))))))
      (#\D (%fmt-integer out fd args control 10 0))
      (#\B (%fmt-integer out fd args control 2 0))
      (#\O (%fmt-integer out fd args control 8 0))
      (#\X (%fmt-integer out fd args control 16 0))
      (#\R
       (let ((radix (%fmt-param fd 0 nil args control)))
         (cond (radix
                (unless (and (integerp radix) (<= 2 radix 36)) (%invalid-format control))
                (%fmt-integer out fd args control radix 1))
               (t (let ((n (%fmt-next args control)))
                    (unless (integerp n) (%invalid-format control))
                    (%fmt-write out (cond ((and (%fd-at fd) (%fd-colon fd)) (%fmt-roman n t control))
                                          ((%fd-at fd) (%fmt-roman n nil control))
                                          ((%fd-colon fd) (%fmt-ordinal n))
                                          (t (%fmt-cardinal n)))))))))
      (#\P
       (when (%fd-colon fd)
         (when (eql (%fargs-pos args) 0) (%invalid-format control))
         (setf (%fargs-pos args) (- (%fargs-pos args) 1)))
       (let ((one (eql (%fmt-next args control) 1)))
         (%fmt-write out (if (%fd-at fd) (if one "y" "ies") (if one "" "s")))))
      (#\C
       (let ((arg (%fmt-next args control)))
         (unless (characterp arg) (%invalid-format control))
         (%fmt-write out (%fmt-char-text arg (%fd-colon fd) (%fd-at fd)))))
      (#\F (%fmt-float-fixed out fd args control))
      (#\E (%fmt-float-exponential out fd args control))
      (#\G (%fmt-float-general out fd args control))
      (#\$ (%fmt-dollars out fd args control))
      (#\% (%fmt-repeat out #\Newline (%fmt-param fd 0 1 args control)))
      (#\&
       (let ((count (%fmt-param fd 0 1 args control)))
         (when (plusp count)
           (when (if (stringp out)
                     (if (zerop (length out)) fresh (not (eql (char out (- (length out) 1)) #\Newline)))
                     (%mid-line out))
             (%fmt-char out #\Newline))
           (%fmt-repeat out #\Newline (- count 1)))))
      (#\| (%fmt-repeat out #\Page (%fmt-param fd 0 1 args control)))
      (#\~ (%fmt-repeat out #\~ (%fmt-param fd 0 1 args control)))
      (#\T
       (when (or (%fmt-pretty-p out) (not (%fd-colon fd)))
         (%fmt-tab out (%fd-colon fd) (%fd-at fd)
                   (%fmt-param fd 0 1 args control) (%fmt-param fd 1 1 args control))))
      (#\*
       (let* ((amount (%fmt-param fd 0 (if (%fd-at fd) 0 1) args control))
              (items (%fargs-items args)) (pos (%fargs-pos args))
              (target (cond ((%fd-at fd) amount)
                            ((%fd-colon fd) (- pos amount))
                            (t (+ pos amount)))))
         (unless (<= 0 target (length items)) (%invalid-format control))
         (setf (%fargs-pos args) target)))
      (#\?
       (let* ((items (%fmt-indirect args control))
              (source (if (%fd-at fd) args (%fargs-of (%fmt-next args control)))))
         (catch '%format-up (%fmt-run items source out control fresh))))
      (#\[
       (let ((clauses (%fd-clauses fd)))
         (cond ((%fd-at fd)
                (unless (eql (length clauses) 1) (%invalid-format control))
                (let ((value (%fmt-next args control)))
                  (when value
                    (setf (%fargs-pos args) (- (%fargs-pos args) 1))
                    (when (%fargs-state args) (setf (%fargs-back args) (list value)))
                    (%fmt-run (first clauses) args out control fresh))))
               ((%fd-colon fd)
                (unless (eql (length clauses) 2) (%invalid-format control))
                (%fmt-run (if (%fmt-next args control) (second clauses) (first clauses))
                          args out control fresh))
               (t
                (let ((index (or (%fmt-param fd 0 nil args control) (%fmt-next args control))))
                  (unless (integerp index) (%invalid-format control))
                  (let ((default (%fd-default fd)))
                    (cond ((and (<= 0 index) (< index (if default (- (length clauses) 1) (length clauses))))
                           (%fmt-run (nth index clauses) args out control fresh))
                          (default (%fmt-run (nth default clauses) args out control fresh)))))))))
      (#\{ (%fmt-iterate fd args out control fresh))
      (#\(
       (let ((inner (%fmt-buffer)))
         (unwind-protect
              (%fmt-run (%fd-body fd) args inner control fresh)
           (%fmt-write out (%fmt-case (coerce inner 'simple-string) fd)))))
      (#\< (%fmt-justify fd args out control fresh))
      (#\^
       ;; ~:^ asks whether the enclosing ~:{ has another sublist.
       (when (cond ((%fd-params fd) (%fmt-escape-p fd args control))
                   ((and (%fd-colon fd) (boundp '*fmt-sublists*) *fmt-sublists*)
                    (zerop (%fmt-remaining *fmt-sublists*)))
                   (t (zerop (%fmt-remaining args))))
         (throw '%format-up (if (%fd-colon fd) :all :one))))
      (#\/ (%fmt-call-user out fd args control))
      ;; Conditional newlines and indentation act only on a pretty stream.
      (#\_ (when (%fmt-pretty-p out)
             (%pprint-newline (cond ((and (%fd-colon fd) (%fd-at fd)) :mandatory)
                                    ((%fd-colon fd) :fill) ((%fd-at fd) :miser) (t :linear))
                              out)))
      (#\I (when (%fmt-pretty-p out)
             (%pprint-indent (if (%fd-colon fd) :current :block)
                             (%fmt-param fd 0 0 args control) out)))
      (otherwise (%invalid-format control)))))

;;; ~<prefix~;body~;suffix~:> is PPRINT-LOGICAL-BLOCK over the next argument,
;;; or over the remaining arguments with ~@<. Each argument the body takes
;;; is a PPRINT-POP. ~:@> adds a fill newline after each run of blanks in
;;; the body's text (CLHS 22.3.5.2).
(defun %fmt-logical-block (fd args out control)
  (let* ((clauses (%fd-clauses fd))
         (prefix (cond ((cdr clauses) (%fmt-literal (first clauses)))
                       ((%fd-colon fd) "(") (t "")))
         (body (if (cdr clauses) (second clauses) (first clauses)))
         (suffix (cond ((cddr clauses) (%fmt-literal (third clauses)))
                       ((%fd-colon fd) ")") (t "")))
         (object (if (%fd-at fd)
                     (let ((rest nil) (items (%fargs-items args)))
                       (loop for i from (- (length items) 1) downto (%fargs-pos args)
                             do (push (svref items i) rest))
                       ;; ~@<...~:> takes every remaining argument, used or not.
                       (setf (%fargs-pos args) (length items))
                       rest)
                     (%fmt-next args control)))
         (body (if (%fd-end-at fd) (%fmt-fill-blanks body) body)))
    (flet ((run (stream state)
             (let ((inner (%make-fargs #())))
               (setf (%fargs-state inner) state (%fargs-stream inner) stream)
               (catch '%pp-block-end
                 (catch '%format-up (%fmt-run body inner stream control nil))))))
      (if (%fd-per-line fd)
          (%fmt-block out object nil prefix suffix #'run)
          (%fmt-block out object prefix nil suffix #'run)))))

(defun %fmt-block (out object prefix per-line suffix function)
  (if (stringp out)
      ;; FORMAT's own buffer: lay the block out from the buffer's column.
      (let ((s (%open)) (*%pp-start-column* (%fmt-column out)))
        (%pp-logical-block s object prefix per-line suffix function)
        (%fmt-write out (%get-output-stream-string s)))
      (%pp-logical-block out object prefix per-line suffix function)))

;;; Split each literal of BODY after runs of blanks, with :%FILL between,
;;; also inside nested directives except another ~<. Parsed directives may
;;; be shared, so nested ones are copied.
(defun %fmt-fill-blanks (body)
  (let ((out nil))
    (dolist (item body (nreverse out))
      (if (not (stringp item))
          (push (if (and (%fd-p item) (not (eql (%fd-char item) #\<))
                         (or (%fd-body item) (%fd-clauses item)))
                    (let ((new (%make-fd (%fd-char item) (%fd-params item) (%fd-colon item) (%fd-at item))))
                      (setf (%fd-body new) (and (%fd-body item) (%fmt-fill-blanks (%fd-body item)))
                            (%fd-clauses new) (mapcar #'%fmt-fill-blanks (%fd-clauses item))
                            (%fd-default new) (%fd-default item)
                            (%fd-end-colon new) (%fd-end-colon item)
                            (%fd-end-at new) (%fd-end-at item)
                            (%fd-overflow new) (%fd-overflow item)
                            (%fd-name new) (%fd-name item)
                            (%fd-per-line new) (%fd-per-line item))
                      new)
                    item)
                out)
          (let ((start 0) (i 0) (n (length item)))
            (loop while (< i n) do
              (if (eql (char item i) #\Space)
                  (let ((j i))
                    (loop while (and (< j n) (eql (char item j) #\Space)) do (setf j (+ j 1)))
                    (push (subseq item start j) out)
                    (push :%fill out)
                    (setf start j i j))
                  (setf i (+ i 1))))
            (when (< start n) (push (subseq item start n) out)))))))

(defun %fmt-iterate (fd args out control fresh)
  (let* ((limit (%fmt-param fd 0 nil args control))
         (body (or (%fd-body fd) (%fmt-indirect args control)))
         (once (%fd-end-colon fd))
         (count 0)
         (source (if (%fd-at fd) args (%fargs-of (%fmt-next args control)))))
    (loop
      (when (and limit (>= count limit)) (return))
      (when (and (zerop (%fmt-remaining source)) (not (and once (eql count 0)))) (return))
      (let* ((before (%fargs-pos source))
             (result
              (catch '%format-up
                (if (%fd-colon fd)
                    (let ((sub (if (zerop (%fmt-remaining source)) nil (%fmt-next source control)))
                          (*fmt-sublists* source))
                      (%fmt-run body (%fargs-of sub) out control fresh))
                    (%fmt-run body source out control fresh))
                nil)))
        (setf count (+ count 1))
        (when (or (eq result :all) (and (eq result :one) (not (%fd-colon fd)))) (return))
        ;; A body that consumes nothing would repeat forever.
        (when (and (null limit) (eql before (%fargs-pos source)) (plusp (%fmt-remaining source)))
          (%invalid-format control))))))

;;; The literal text of a logical block's prefix or suffix clause.
(defun %fmt-literal (items)
  (with-output-to-string (s)
    (dolist (item items) (when (stringp item) (write-string item s)))))

(defun %fmt-justify (fd args out control fresh)
  (if (%fd-end-colon fd)
      (%fmt-logical-block fd args out control)
      (let* ((mincol (%fmt-param fd 0 0 args control)) (colinc (%fmt-param fd 1 1 args control))
             (minpad (%fmt-param fd 2 0 args control)) (padchar (%fmt-param fd 3 #\Space args control))
             (overflow (%fd-overflow fd))
             (clauses (%fd-clauses fd))
             (prefix nil) (spare 0) (line-width 72) (segments nil))
        (catch '%format-up
          ;; ~:; consumes its arguments even if the result fits on this
          ;; line. The first segment never contributes to the field width.
          (when overflow
            (let ((inner (%fmt-buffer)))
              (%fmt-run (pop clauses) args inner control fresh)
              (setf prefix (coerce inner 'simple-string)
                    spare (%fmt-param overflow 0 0 args control)
                    line-width (%fmt-param overflow 1 72 args control))))
          (dolist (clause clauses)
            (let ((inner (%fmt-buffer)))
              (%fmt-run clause args inner control fresh)
              (push (coerce inner 'simple-string) segments))))
        (setf segments (nreverse segments))
        ;; MINPAD applies at each gap: between segments, and before or
        ;; after them with : or @. A single segment alone has no gap and is
        ;; right-justified (CLHS 22.3.6.2). Each gap takes its share of
        ;; what is left, so the remainder goes to the later gaps.
        (let* ((pad-left (%fd-colon fd)) (pad-right (%fd-at fd))
               (gaps (+ (max 0 (- (length segments) 1)) (if pad-left 1 0) (if pad-right 1 0)))
               (chars (+ (* gaps minpad) (loop for s in segments sum (length s))))
               (width (if (> chars mincol)
                          (+ mincol (* (ceiling (- chars mincol) (max colinc 1)) (max colinc 1)))
                          mincol))
               (padding (+ (- width chars) (* gaps minpad))))
          (when (and prefix (> (+ (%fmt-column out) width spare) line-width))
            (%fmt-write out prefix))
          (flet ((gap ()
                   (let ((n (if (zerop gaps) padding (truncate padding gaps))))
                     (setf padding (- padding n) gaps (- gaps 1))
                     (%fmt-repeat out padchar n))))
            (when (or pad-left (and (not pad-right) (null (cdr segments)))) (gap))
            (when segments
              (%fmt-write out (car segments))
              (dolist (segment (cdr segments))
                (gap)
                (%fmt-write out segment)))
            (when pad-right (gap)))))))

;;; FORMAT with a control string.
(defun %format-control (destination control args &optional remaining)
  ;; Write directly for pretty blocks and Gray tabs so the stream sees
  ;; the preceding text. REMAINING returns the unused arguments (FORMATTER).
  (let* ((items (%fmt-parse control))
         (stream (if (eq destination t) *standard-output* destination))
         (direct (cond ((%pretty-stream-p stream) stream)
                       ((and stream (not (%output-p stream)) (not (stringp stream)))
                        (let ((target (%stream-endpoint stream nil)))
                          (when (and (not (%output-p target)) (not (%input-p target))
                                     (%gray-stream-p target))
                            target)))))
         (out (or direct (%fmt-buffer)))
         (fargs (%fargs-of args)))
    (let ((*%fmt-origin* (cons out (unless direct destination))))
      (catch '%format-up
        (%fmt-run items fargs out control (%mid-line destination))))
    (cond (remaining
           (unless direct (%send destination (coerce out 'simple-string)))
           (nthcdr (%fargs-pos fargs) args))
          (direct nil)
          (destination (%send destination (coerce out 'simple-string)) nil)
          (t (coerce out 'simple-string)))))

;;; The function FORMATTER makes: format to STREAM, return unused arguments.
(defun %formatter-run (stream control args)
  (%format-control stream control args t))
