;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defvar *labels*)
(defvar *source-offsets* nil)
;;; NIL, or a cell whose car a non-recursive read sets to the character
;;; position where its form starts: after whitespace, comments and
;;; skipped #+ and #- forms. LOAD and COMPILE-FILE bind it.
(defvar *form-start* nil)
(defvar *suppress*)
(defvar *depth*)
;; In a line-oriented REPL, count the lists and vectors the reader has
;; opened. On a read error the caller still needs their closing delimiters.
(defvar *reading-line* nil)

(defvar *feature-expression*)
(defparameter +skip+ (gensym))
(defparameter +dot+ (gensym))
(defparameter +end+ (gensym))

;;; Shared reader
(defstruct comma kind value)
(defstruct link number)

(defun incomplete-input (stream message)
  (declare (ignorable stream message))
  (if *reading-line* (throw 'need-line nil)
      #+egcl (error 'end-of-file :stream stream)
      #-egcl (error message)))

(defun whitespace (c)
  (case c ((#\Space #\Tab #\Newline #\Return #\Page) t)))

(defun skip-block-comment (stream)
  ;; The opening pair has been consumed. Delimiters never overlap,
  ;; and quotes, line comments and dispatch syntax are inert here.
  (let ((depth 1))
    (loop while (plusp depth) do
      (let ((ch (read-char stream nil)))
        (cond ((null ch) (incomplete-input stream "Unclosed block comment"))
              ((and (eql ch #\#) (eql (peek-char nil stream nil) #\|))
               (read-char stream) (incf depth))
              ((and (eql ch #\|) (eql (peek-char nil stream nil) #\#))
               (read-char stream) (decf depth)))))))

(defun reader-syntax (w c)
  ;; A copied character takes its source's syntax, but retains its own
  ;; spelling and constituent traits. T denotes a user terminator.
  (and c (or (reader-terminator-p w c) c)))

(defun token-terminator-p (syntax)
  (or (eq syntax t) (whitespace syntax)
      (case syntax ((#\( #\) #\' #\" #\; #\` #\,) t))))

(defun next-char (w stream)
  (loop for c = (peek-char nil stream nil nil)
        for syntax = (reader-syntax w c)
        do (cond ((whitespace syntax) (read-char stream))
                 ((eql syntax #\;) (read-char stream) (read-line stream nil nil))
                 (t (return (values c syntax))))))

(defun read-string-literal (w stream delimiter)
  ;; The opening quote is consumed. Keep the decoded prefix in a single
  ;; buffer so a long literal doesn't allocate a stream chunk per character.
  (let ((buffer (make-string 16)) (used 0))
    (loop for c = (read-char stream) do
      (when (eql c delimiter)
        (let ((text (if (= used (length buffer)) buffer (subseq buffer 0 used))))
          #+egcl
          (when (and (member (egcl-ext:readtable-base-char-preference *readtable*) '(:strings :both))
                     (every (lambda (ch) (typep ch 'base-char)) text))
            (return (coerce text 'simple-base-string)))
          (return text)))
      (when (= used (length buffer))
        (setf buffer (replace (make-string (+ used used)) buffer)))
      (setf (char buffer used) (if (eql (reader-syntax w c) #\\) (read-char stream) c))
      (incf used))))

(defun character-token (w stream)
  ;; The first character is literal, even when it terminates other tokens.
  (let* ((first (read-char stream))
         (name (with-output-to-string (out)
                 (write-char first out)
                 (loop for c = (peek-char nil stream nil nil)
                       until (or (null c) (token-terminator-p (reader-syntax w c)))
                       do (write-char (read-char stream) out)))))
    (unless *suppress*
      (if (= 1 (length name)) first
          (or #+egcl (name-char name)
              #-egcl (and (or (string-equal name "Null") (string-equal name "Nul"))
                          (code-char 0))
              #-egcl (cdr (assoc name '(("Space" . #\Space) ("Newline" . #\Newline)
                                 ("Linefeed" . #\Newline)
                                 ("Tab" . #\Tab) ("Return" . #\Return)
                                 ("Page" . #\Page) ("Backspace" . #\Backspace)
                                 ("Rubout" . #\Rubout)) :test #'string-equal))
              (error "Unknown character name ~A" name))))))

;; Base 10^8 keeps every intermediate within a target fixnum. Only
;; doubling, comparison and subtraction are needed for binary division.
(defun decimal-limbs (digits count zeros size)
  (let ((v (make-array size :initial-element 0)) (i 0) (factor 1))
    (dotimes (j (+ count zeros))
      (when (= factor 100000000) (incf i) (setf factor 1))
      (unless (< j zeros)
        (incf (aref v i) (* factor (aref digits (- (+ count zeros) j 1)))))
      (setf factor (* 10 factor)))
    v))

(defun double-limbs (v)
  (let ((carry 0))
    (dotimes (i (length v))
      (let ((x (+ (aref v i) (aref v i) carry)))
        (setf carry (if (< x 100000000) 0 1)
              (aref v i) (if (zerop carry) x (- x 100000000)))))
    (assert (zerop carry))))

(defun compare-limbs (a b)
  (loop for i downfrom (1- (length a)) to 0 do
    (unless (= (aref a i) (aref b i))
      (return-from compare-limbs (- (aref a i) (aref b i)))))
  0)

(defun subtract-limbs (a b)
  (let ((borrow 0))
    (dotimes (i (length a))
      (let ((x (- (aref a i) (aref b i) borrow)))
        (setf borrow (if (minusp x) 1 0)
              (aref a i) (if (zerop borrow) x (+ x 100000000)))))
    (assert (zerop borrow))))

(defun decimal-float (digits count magnitude sticky negative wide)
  ;; MAGNITUDE is the decimal exponent of the first significant digit.
  ;; Stop normalizing at the minimum exponent to round subnormals once.
  (let* ((precision (if wide 53 24)) (bias (if wide 1023 127))
         (hidden (ash 1 (1- precision))) (exp 0) (bits 0)
         (sign (if negative 2147483648 0)))
    (when (and (plusp count) (>= magnitude (if wide -324 -46)))
      (when (> magnitude (if wide 308 38)) (error "Floating-point literal overflow"))
      (let* ((power (- (1+ magnitude) count))
             (size (1+ (ceiling (max (+ count (max 0 power)) (1+ (- power))) 8)))
             (a (decimal-limbs digits count (max 0 power) size))
             (b (decimal-limbs #(1) 1 (max 0 (- power)) size)))
        (loop while (>= (compare-limbs a b) 0) do (double-limbs b) (incf exp))
        (loop while (and (> exp (- 1 bias)) (< (compare-limbs a b) 0))
              do (double-limbs a) (decf exp))
        (block significand
          (dotimes (i precision)
            (setf bits (+ bits bits))
            (let ((delta (compare-limbs a b)))
              ;; If the next bit consumes the remainder exactly, all
              ;; remaining bits are zero and there is no rounding step.
              (when (zerop delta)
                (setf bits (ash (1+ bits) (- precision i 1)))
                (return-from significand))
              (when (plusp delta)
                (subtract-limbs a b)
                (incf bits)))
            (double-limbs a))
          (let ((half (compare-limbs a b)))
            (when (or (plusp half) (and (zerop half) (or sticky (oddp bits))))
              (incf bits))))
        (when (= bits (+ hidden hidden)) (incf exp) (setf bits hidden))
        (when (> exp bias) (error "Floating-point literal overflow"))))
    (let ((field (if (< bits hidden) 0 (+ bias exp)))
          (fraction (if (< bits hidden) bits (- bits hidden))))
      (if wide
          (binary64-value (ldb (byte 32 0) fraction)
                          (+ sign (ash field 20) (ash fraction -32)))
          (binary32-value (+ sign (ash field 23) fraction))))))

(defun decimal-token (s)
  ;; Integer syntax in *READ-BASE* has already had first refusal.
  (let* ((len (length s)) (negative (eql #\- (char s 0)))
         (i (if (find (char s 0) "+-") 1 0))
         (point nil) (total 0) (leading 0) (count 0) (sticky nil)
         (marker nil) (power 0) (digits nil))
    (loop while (< i len) do
      (let* ((c (char s i)) (digit (digit-char-p c 10)))
        (cond (digit
               (incf total)
               (cond ((and (zerop count) (zerop digit)) (incf leading))
                     ;; Every binary64 rounding midpoint is a multiple
                     ;; of 2^-1075 and has < 1100 significant decimals.
                     ;; Beyond this prefix only an exact tie can change.
                     ((< count 1100)
                      (unless digits (setf digits (make-array (min len 1100))))
                      (setf (aref digits count) digit)
                      (incf count))
                     ((plusp digit) (setf sticky t))))
              ((and (eql c #\.) (not point)) (setf point total))
              (t (return))))
      (incf i))
    (when (zerop total) (return-from decimal-token nil))
    (cond ((< i len)
           (setf marker (char-upcase (char s i)))
           (unless (find marker "ESFDL") (return-from decimal-token nil))
           (incf i)
           (let ((minus (and (< i len) (eql (char s i) #\-))))
             (when (and (< i len) (find (char s i) "+-")) (incf i))
             (when (= i len) (return-from decimal-token nil))
             (loop while (< i len) do
               (let ((d (digit-char-p (char s i) 10)))
                 (unless d (return-from decimal-token nil))
                 (when (< power (+ len 1024)) (setf power (+ (* 10 power) d))))
               (incf i))
             (when minus (setf power (- power)))))
          ((null point) (return-from decimal-token nil))
          ((= point total)
           (return-from decimal-token (parse-integer s :end (1- len) :radix 10))))
    (decimal-float digits count (+ power (- (or point total) leading 1))
                   sticky negative
                   (cond ((member marker '(#\D #\L)) t)
                         ((member marker '(#\S #\F)) nil)
                         (t (member *read-default-float-format* '(double-float long-float)))))))

(defun ratio-token (stream s radix)
  ;; A sign belongs only to the numerator. Validate both fields before
  ;; parsing, so names such as 1/FOO remain ordinary symbols in base ten.
  (let ((slash (position #\/ s)))
    (when slash
      (let ((start (if (find (char s 0) "+-") 1 0)))
        (when (and (< start slash) (< (1+ slash) (length s))
                   (loop for i from start below (length s)
                         always (or (= i slash) (digit-char-p (char s i) radix))))
          (let ((n (parse-integer s :end slash :radix radix))
                (d (parse-integer s :start (1+ slash) :radix radix)))
            (when (zerop d) (error 'reader-error :stream stream))
            (/ n d)))))))

(defun token (w stream &optional fresh radix)
  ;; NAME-ESCAPED: an escape follows the last package marker, so the
  ;; symbol name may be empty, as in :|| or CL-USER::||.
  (let ((bars nil) (escaped nil) (name-escaped nil) (colons nil)
        (mode (readtable-case *readtable*)) (upper nil) (lower nil) (letters nil)
        (buffer (make-array 12 :element-type 'character :adjustable t :fill-pointer 0)))
    (loop for c = (peek-char nil stream nil nil)
          for syntax = (reader-syntax w c)
          until (or (null c) (and (not bars) (token-terminator-p syntax)))
          do (read-char stream)
             (cond ((eql syntax #\\)
                    (setf escaped t name-escaped t)
                    (vector-push-extend (read-char stream) buffer))
                   ((eql syntax #\|) (setf bars (not bars) escaped t name-escaped t))
                   (bars (vector-push-extend c buffer))
                   ((and (not *suppress*) (or (whitespace c) (eql c #\Backspace) (eql c #\Rubout)))
                    (error 'reader-error :stream stream))
                   (t (when (eql c #\:)
                        (push (length buffer) colons)
                        (setf name-escaped nil))
                      (case mode
                        (:upcase (setf c (char-upcase c)))
                        (:downcase (setf c (char-downcase c)))
                        (:invert
                         (cond ((not (eql c (char-downcase c)))
                                (setf upper t) (push (length buffer) letters))
                               ((not (eql c (char-upcase c)))
                                (setf lower t) (push (length buffer) letters)))))
                      (vector-push-extend c buffer))))
    (when (not (eq upper lower))
      (dolist (i letters)
        (let ((c (char buffer i)))
          (setf (char buffer i) (if upper (char-downcase c) (char-upcase c))))))
    (when bars (incomplete-input stream "Unclosed symbol escape"))
    (let ((s (coerce buffer 'simple-string)))
      (cond (*suppress* nil)
            (radix
             (unless (and (<= 2 radix 36) (not escaped))
               (error "Invalid radix integer ~A in base ~D" s radix))
             (or (ratio-token stream s radix) (parse-integer s :radix radix)))
            ((and (zerop (length s)) (not escaped)) (error "Empty token"))
            (fresh (when colons (error 'reader-error :stream stream))
                   (make-symbol s))
            ((and (not escaped) (eql (char s 0) #\.)
                  (loop for c across s always (eql c #\.)))
             (if (= (length s) 1) +dot+ (error 'reader-error :stream stream)))
            ((and (not escaped)
                  (let ((start (if (find (char s 0) "+-") 1 0)))
                    (and (< start (length s))
                         (every (lambda (c) (digit-char-p c *read-base*)) (subseq s start)))))
             (parse-integer s :radix *read-base*))
            ((and (not escaped) (null colons)
                  (ratio-token stream s *read-base*)))
            ((and (not escaped) (null colons)
                  (find (char s 0) "+-.0123456789") (decimal-token s)))
            ((null colons)
             (target-symbol w (when *feature-expression* "KEYWORD") s))
            ((and (equal colons '(0)) (or (> (length s) 1) name-escaped))
             (target-symbol w "KEYWORD" (subseq s 1)))
            ((and (plusp (car (last colons)))
                  (or (null (cdr colons))
                      (and (= 2 (length colons)) (= (first colons) (1+ (second colons)))))
                  (or (< (1+ (first colons)) (length s)) name-escaped))
             (target-symbol w (subseq s 0 (car (last colons)))
                            (subseq s (1+ (first colons))) (cdr colons) t))
            (t (error "Invalid package marker in ~A" s))))))

(defun lower-backquote (w x)
  (cond ((comma-p x)
         (unless (eq :plain (comma-kind x)) (error "Splice outside list elements"))
         (comma-value x))
        ;; Vector elements participate in backquote just like list
        ;; elements. Expand splices before constructing the vector.
        ((simple-vector-p x)
         (list (target-symbol w "COMMON-LISP" "COERCE")
               (lower-backquote w (coerce x 'list)) '(quote simple-vector)))
        ((atom x) (list 'quote x))
        ((and (comma-p (car x)) (member (comma-kind (car x)) '(:splice :destructive)))
         (list (if (eq (comma-kind (car x)) :splice) 'append 'nconc)
               (comma-value (car x)) (lower-backquote w (cdr x))))
        (t (let ((head (lower-backquote w (car x))))
             ;; In ``(,,@forms . tail) the outer expansion can insert
             ;; zero or more arguments before the final tail.
             (list (if (and (comma-p head) (not (eq (comma-kind head) :plain)))
                       'list* 'cons)
                   head (lower-backquote w (cdr x)))))))

(defun enabled (expr features)
  (if (atom expr) (member expr features)
      (flet ((test (e) (enabled e features)))
        (ecase (car expr)
          (:and (every #'test (cdr expr)))
          (:or (some #'test (cdr expr)))
          (:not (assert (= 2 (length expr))) (not (test (second expr))))))))

(defun reader-failure (stream text)
  (error (%with-report (make-condition 'reader-error :stream stream) text)))

;;; A user reader macro returns zero values for skipped text.
(defun macro-result (w function &rest arguments)
  (declare (ignorable w))
  (let ((values (let ((*read-suppress* *suppress*)
                      #+egcl (egcl-prim::*recursive-reader* (world-recursive-reader w)))
                  #+egcl (declare (special egcl-prim::*recursive-reader*))
                  (multiple-value-list (apply function arguments)))))
    (cond ((null values) +skip+) (*suppress* nil) (t (car values)))))

(defun read-target (w stream &optional (eof-error-p t) eof-value consume-space suppress recursive)
  ;; Most forms have no circularity labels. Allocate on the first #n=.
  (let ((*labels* nil) (*suppress* suppress)
        (*depth* (if (and recursive (boundp '*depth*)) *depth* 0))
        (*feature-expression* nil) (boundary nil))
    (labels
        ((read-token (&optional fresh radix)
           (let ((value (token w stream fresh radix)))
             (when consume-space (setf boundary (file-position stream)))
             value))
         (required ()
           (loop for x = (item)
                 unless (eq x +skip+) return
                   (cond ((eq x +end+) (incomplete-input stream "Expected form"))
                         ((eq x +dot+) (error 'reader-error :stream stream)) (t x))))
         (sequence-form (&optional vectorp)
           (when *reading-line* (incf *reading-line*))
           ;; The closing delimiter always follows the last element.
           ;; No inner token can end at the outer whitespace boundary.
           (let ((outer consume-space))
             (setf consume-space nil)
             (prog1 (sequence-items vectorp)
               (setf consume-space outer boundary nil)
               (when *reading-line* (decf *reading-line*)))))
         (sequence-items (vectorp)
           (loop with elements = nil for c = (next-char w stream)
                 do (cond ((null c) (incomplete-input stream "Unclosed list"))
                          ((and (eql c #\)) (eql (reader-syntax w c) #\))) (read-char stream) (return (nreverse elements)))
                          (t (let ((x (item)))
                               (cond ((or *suppress* (eq x +skip+)))
                                     ((eq x +dot+)
                                      (when (or vectorp (null elements))
                                        (error 'reader-error :stream stream))
                                      (let ((tail (required)))
                                        (loop until (eql (next-char w stream) #\)) do
                                          (unless (eq (item) +skip+)
                                            (error 'reader-error :stream stream)))
                                        (read-char stream)
                                        (return (nreconc elements tail))))
                                     (t (push x elements))))))))
         (complex-token ()
           ;; Consume one object even in a skipped conditional. Inspect
           ;; the spine directly so dotted and cyclic lists cannot hang.
           (let ((parts (required)))
             (when consume-space (setf boundary (file-position stream)))
             (unless *suppress*
               (unless (and (consp parts) (consp (cdr parts))
                            (null (cddr parts)) (typep (car parts) 'real)
                            (typep (second parts) 'real))
                 (error 'reader-error :stream stream))
               (complex (car parts) (second parts)))))
         (bit-token (size)
           ;; Consume the whole token even in a skipped feature branch.
           ;; Validate before allocating the requested (possibly padded) size.
           (let ((bits (unless *suppress*
                         (make-array 16 :element-type 'bit :adjustable t :fill-pointer 0))))
             (loop for c = (peek-char nil stream nil nil)
                   until (or (null c) (token-terminator-p (reader-syntax w c)))
                   do (read-char stream)
                      (unless *suppress*
                        (vector-push-extend
                         (case c (#\0 0) (#\1 1)
                           (otherwise (error 'reader-error :stream stream)))
                         bits)))
             (when consume-space (setf boundary (file-position stream)))
             (unless *suppress*
               (let* ((n (length bits)) (length (or size n)))
                 (when (or (> n length) (and (zerop n) (plusp length))
                           (>= length array-dimension-limit))
                   (error 'reader-error :stream stream))
                 (let ((result (make-array length :element-type 'bit
                                           :initial-element (if (zerop n) 0 (aref bits (1- n))))))
                   (dotimes (i n result) (setf (aref result i) (aref bits i))))))))
         (vector-token (size)
           (let ((items (sequence-form t)))
             (unless *suppress*
               (let* ((count (length items)) (size (or size count)))
                 (when (or (< size count) (>= size array-dimension-limit)
                           (and (plusp size) (zerop count)))
                   (error 'reader-error :stream stream))
                 (if (= size count)
                     (coerce items 'simple-vector)
                     (replace (make-array size :initial-element (car (last items))) items))))))
         (dispatch (prefix)
           ;; CLHS *READ-SUPPRESS*: parse the decimal argument even when
           ;; skipping. User macros still receive it, standard macros ignore it.
           (let ((ch (read-char stream)) (n nil))
             (loop while (digit-char-p ch) do
               (setf n (+ (* 10 (or n 0)) (digit-char-p ch))
                     ch (read-char stream)))
             (let ((user (reader-macro w prefix ch)))
               (when user (return-from dispatch (macro-result w user stream ch n))))
             (unless *suppress*
               ;; Only #R, #A and the two label macros require an argument.
               (when (if n (not (find ch "*(rRaA=#")) (find ch "rRaA=#"))
                 (error 'reader-error :stream stream)))
             (case ch
               (#\| (skip-block-comment stream) +skip+)
               ((#\c #\C) (complex-token))
               (#\* (bit-token n))
               ((#\x #\X) (read-token nil 16))
               ((#\o #\O) (read-token nil 8))
               ((#\b #\B) (read-token nil 2))
               (#\\ (character-token w stream))
               (#\' (list 'function (required)))
               (#\( (vector-token n))
               (#\: (read-token t))
               ;; #S(name slot value ...): the structure's standard
               ;; constructor, slot names as keywords (CLHS 2.4.8.13).
               ((#\s #\S)
                (let ((form (required)))
                  (unless *suppress*
                    (unless (and (consp form) (symbolp (car form)) (listp (cdr form)))
                      (error 'reader-error :stream stream))
                    ;; The MOP library does it; a unit without one cannot.
                    (let ((make (find-symbol "READ-STRUCTURE" "EGCL-MOP")))
                      (if (and make (fboundp make))
                          (funcall make (car form) (cdr form))
                          (error 'reader-error :stream stream))))))
               ((#\p #\P)
                ;; A suppressed pathname still consumes one whole object.
                (let ((text (required)))
                  (unless *suppress*
                    (unless (stringp text) (error "Expected string after #P"))
                    (read-physical-path w text))))
               ((#\+ #\-)
                ;; Read and test the feature expression even while
                ;; suppressed, as SBCL does: a true test then consumes one
                ;; object, a false one none, so nested conditionals in a
                ;; skipped form consume what they would otherwise.
                (let* ((expr (let ((*feature-expression* t) (*suppress* nil)) (required)))
                       (reader (world-feature-reader w))
                       (features (if reader (funcall reader) (world-features w)))
                       (skip (if (eql ch #\+) (not (enabled expr features))
                                 (enabled expr features))))
                  (if skip (let ((*suppress* t)) (required) +skip+) (required))))
               (#\. (let ((form (required)))
                      (unless *suppress*
                        ;; With *READ-EVAL* false, #. is a READER-ERROR (CLHS 2.4.8.6).
                        (unless *read-eval* (error 'reader-error :stream stream))
                        (unless (and (world-evaluator w) (world-literal-validator w))
                          (error "Target read-time evaluation disabled"))
                        (let ((value (funcall (world-evaluator w) form)))
                          (funcall (world-literal-validator w) w value)
                          value))))
               ((#\r #\R) (read-token nil n))
               ((#\a #\A)
                ;; Nested sequences give the dimensions: the first
                ;; element at each of N levels has the next length.
                (let ((contents (required)))
                  (unless *suppress*
                    (let ((dimensions nil) (x contents))
                      (dotimes (i n)
                        (unless (typep x 'sequence) (error 'reader-error :stream stream))
                        (push (length x) dimensions)
                        (setf x (if (plusp (length x)) (elt x 0) nil)))
                      (if (= n 1)
                          (coerce contents 'simple-vector)
                          ;; Compiled library code allocates only
                          ;; vectors inline, so call the function.
                          (funcall 'make-array (nreverse dimensions)
                                   :initial-contents contents))))))
               (#\= (cond (*suppress* +skip+)
                          (t (unless *labels* (setf *labels* (make-hash-table)))
                             (when (nth-value 1 (gethash n *labels*))
                               (error "Duplicate label ~D" n))
                             (setf (gethash n *labels*) (make-link :number n))
                             (setf (gethash n *labels*) (required)))))
               (#\# (unless *suppress*
                      (multiple-value-bind (v found) (and *labels* (gethash n *labels*))
                        (unless found (error "Undefined label ~D" n)) v)))
               (otherwise (error 'reader-error :stream stream)))))
         (item ()
           (multiple-value-bind (ch syntax) (next-char w stream)
             (unless ch (return-from item +end+))
             (let ((user (reader-macro w ch)))
               (when user
                 (read-char stream)
                 (return-from item (macro-result w user stream ch))))
             ;; A user handler may delegate to the original standard
             ;; function. Its one-shot bypass leaves the character itself.
             (case (if (or (eq syntax t) (eq syntax :non-terminating)) ch syntax)
               (#\( (let ((offset (and *source-offsets* (not *suppress*)
                                       (file-position stream))))
                      (read-char stream)
                      (let ((form (sequence-form)))
                        (when (and offset form)
                          (setf (gethash form *source-offsets*) offset))
                        form)))
               (#\) (if *reading-line* (error "Unmatched close")
                        (reader-failure stream "Unmatched close parenthesis ')'")))
               (#\' (read-char stream) (list 'quote (required)))
               (#\" (read-char stream) (read-string-literal w stream ch))
               (#\` (read-char stream)
                    (let ((*depth* (1+ *depth*)))
                      (lower-backquote w (required))))
               (#\, (read-char stream)
                    (unless (plusp *depth*) (reader-failure stream "Comma ',' outside a backquote"))
                    (let ((*depth* (1- *depth*))
                          (kind (case (peek-char nil stream)
                                  (#\@ (read-char stream) :splice)
                                  (#\. (read-char stream) :destructive)
                                  (t :plain))))
                      (make-comma :kind kind :value (required))))
               (#\# (read-char stream) (dispatch ch))
               (otherwise (read-token)))))
         (resolve (x seen)
           (cond ((link-p x)
                  (let ((v (gethash (link-number x) *labels*)))
                    (when (link-p v) (error "Circular label without object"))
                    (resolve v seen)))
                 ((or (consp x) (simple-vector-p x))
                  (unless (gethash x seen)
                    (setf (gethash x seen) t)
                    (if (consp x)
                        (setf (car x) (resolve (car x) seen)
                              (cdr x) (resolve (cdr x) seen))
                        (dotimes (i (length x))
                          (setf (aref x i) (resolve (aref x i) seen)))))
                  x)
                 (t x))))
      (loop for x = (let ((cell (and (not recursive) *form-start*)))
                      (if cell
                          (progn (next-char w stream)
                                 (setf (car cell) (file-position stream))
                                 (let ((*form-start* nil)) (item)))
                          (item)))
            unless (eq x +skip+) return
              (cond ((eq x +end+) (if eof-error-p (error 'end-of-file :stream stream) eof-value))
                    ((eq x +dot+) (error 'reader-error :stream stream))
                    (t
                     (when (and boundary (eql boundary (file-position stream))
                                (whitespace (reader-syntax w (peek-char nil stream nil))))
                       (read-char stream))
                     (unless suppress
                       (if (null *labels*) x
                           (resolve x (make-hash-table))))))))))

(defun skip-repl-tail (w stream depth)
  ;; Consume only lexical units. Reading forms here could run reader
  ;; macros or signal a second error in the text we are discarding.
  (let ((*suppress* t))
    (loop while (plusp depth) do
      (multiple-value-bind (ch syntax) (next-char w stream)
        (unless ch (incomplete-input stream "Unclosed list"))
        (cond ((eql syntax #\() (read-char stream) (incf depth))
              ((eql syntax #\)) (read-char stream) (decf depth))
              ((eql syntax #\") (read-char stream) (read-string-literal w stream ch))
              ((eql syntax #\#)
               (read-char stream)
               (loop for sub = (read-char stream) unless (digit-char-p sub) do
                 (case sub
                   (#\( (incf depth))
                   (#\\ (character-token w stream))
                   (#\| (skip-block-comment stream)))
                 (return)))
              ((token-terminator-p syntax) (read-char stream))
              (t (token w stream)))))))

(defun read-repl-item (w in end discard-depth)
  ;; Both REPLs retain the current input on NEED-LINE. Once a read fails,
  ;; retire its prefix immediately so reader macros there never run again.
  (let ((*reading-line* 0))
    (catch 'need-line
      (handler-case
          (if discard-depth
              (progn (skip-repl-tail w in discard-depth) (values :discard nil nil))
              (values :form (read-target w in nil end)))
        (end-of-file () nil)
        (error (c)
          (unless (plusp *reading-line*) (error c))
          (values :discard *reading-line* c))))))

(defun read-text (w text errorp value start end preserve suppress)
  (with-input-from-string (input text :start start :end end)
    (let ((object (read-target w input errorp value (not preserve) suppress)))
      (values object (+ start (file-position input))))))
