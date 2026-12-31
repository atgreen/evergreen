;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.clojure.names (:use))
(defpackage :evergreen.clojure.keywords (:use))
(defpackage :evergreen.clojure (:use :cl :evergreen.core))
(in-package :evergreen.clojure)

(defstruct source stream name (line 1) (column 1) edn-p options
  ;; An interactive session is prompted once for each line it reads.
  ;; STARTED says the form being read already has text on earlier lines.
  prompt (prompted 0) started)
(defstruct (form (:constructor form (value location))) value location metadata)
(defstruct (map-form (:constructor map-form (items set-p))) items set-p)
(defstruct (vector-form (:constructor vector-form (items))) items)
(defstruct (splice (:constructor splice (items))) items)

(defun location (in)
  (format nil "~A:~D:~D" (source-name in) (source-line in) (source-column in)))

(defun prompt-line (in)
  (when (and (source-prompt in) (/= (source-prompted in) (source-line in)))
    (setf (source-prompted in) (source-line in))
    ;; The rest of an entry that was pasted, or sent whole by an editor,
    ;; is already waiting. Asking for each of its lines would be noise.
    (unless (and (source-started in) (listen (source-stream in)))
      (funcall (source-prompt in) (source-started in)))))

(defun ahead (in)
  (prompt-line in)
  (peek-char nil (source-stream in) nil nil))

(defun take (in)
  (prompt-line in)
  (let ((c (read-char (source-stream in) nil nil)))
    (cond ((eql c #\Newline) (incf (source-line in)) (setf (source-column in) 1))
          (c (incf (source-column in))
             (unless (member c '(#\Space #\Tab #\Return #\,)) (setf (source-started in) t))))
    c))

(defun space-p (c)
  (member c '(#\Space #\Tab #\Newline #\Return #\,)))

(defun skip-space (in)
  (loop for c = (ahead in) do
    (cond ((space-p c) (take in))
          ((eql c #\;) (loop for x = (take in) until (or (null x) (eql x #\Newline))))
          (t (return c)))))

(defun escaped-character (digits radix where)
  (unless (and (if (= radix 16) (= (length digits) 4) (<= 1 (length digits) 3))
               (every (lambda (ch) (digit-char-p ch radix)) digits))
    (error "~A: invalid character escape" where))
  (let ((n (parse-integer digits :radix radix)))
    (when (or (and (= radix 8) (> n 255)) (<= #xd800 n #xdfff))
      (error "~A: invalid character code" where))
    (code-char n)))

(defun read-escape (in where)
  (let ((ch (take in)))
    (case ch
      (#\n #\Newline) (#\r #\Return) (#\t #\Tab) (#\b #\Backspace) (#\f #\Page)
      (#\\ #\\) (#\" #\")
      (#\u (escaped-character
            (with-output-to-string (out)
              (loop repeat 4 for c = (take in) while c do (write-char c out)))
            16 where))
      (otherwise
       (unless (and ch (digit-char-p ch 8)) (error "~A: invalid escape" where))
       (escaped-character
        (with-output-to-string (out)
          (write-char ch out)
          (loop repeat 2 for c = (ahead in) while (and c (digit-char-p c 8))
                do (write-char (take in) out)))
        8 where)))))

(defun read-text (in where)
  (with-output-to-string (out)
    (loop for ch = (take in) do
      (cond ((null ch) (error "~A: unterminated string" where))
            ((char= ch #\") (return))
            ((char= ch #\\) (write-char (read-escape in where) out))
            (t (write-char ch out))))))

(defun read-regex (in where)
  ;; The pattern parser consumes escapes. A backslash here quotes the
  ;; next character for delimiter recognition only.
  (let ((text (with-output-to-string (out)
                (loop for ch = (take in) do
                  (unless ch (error "~A: unterminated regex" where))
                  (when (char= ch #\") (return))
                  (write-char ch out)
                  (when (char= ch #\\)
                    (write-char (or (take in) (error "~A: unfinished regex escape" where))
                                out))))))
    (handler-case (re-pattern text)
      (error (e) (error "~A: ~A" where e)))))

(defvar *fn-arguments* nil)

(defun argument-symbol (index)
  (or (gethash index *fn-arguments*)
      (setf (gethash index *fn-arguments*) (gensym "arg__"))))

(defun read-argument (text where)
  (cond ((equal text "%") (argument-symbol 1))
        ((equal text "%&") (argument-symbol :rest))
        ((and (char/= (char text 1) #\0) (every #'digit-char-p (subseq text 1)))
         (argument-symbol (parse-integer text :start 1)))
        (t (error "~A: argument literal must be %, %& or %integer" where))))

(defun read-function-literal (where read-body)
  (when *fn-arguments* (error "~A: nested #() forms are not allowed" where))
  ;; Generate fresh parameters while reading, including any skipped
  ;; positions. A reference to %3 alone still defines a three-argument fn.
  (let* ((*fn-arguments* (make-hash-table))
         (body (funcall read-body #\) where))
         (rest (gethash :rest *fn-arguments*))
         (arity 0))
    (maphash (lambda (key value)
               (declare (ignore value))
               (when (integerp key) (setf arity (max arity key))))
             *fn-arguments*)
    (when (> arity 20) (error "~A: more than 20 positional arguments" where))
    (let ((params (loop for i from 1 to arity collect (form (argument-symbol i) where))))
      (when rest
        (setf params (append params (list (form (clojure-name "&") where) (form rest where)))))
      (list (form (clojure-name "fn*") where) (form (vector-form params) where)
            (form (or body :empty) where)))))

(defun token-text (in first)
  (with-output-to-string (out)
    (write-char first out)
    (loop for c = (ahead in)
          until (or (null c) (space-p c) (find c "()[]{};\"`~^@\\"))
          do (write-char (take in) out))))

(defparameter *named-characters*
  '(("newline" . #\Newline) ("space" . #\Space) ("tab" . #\Tab)
    ("return" . #\Return) ("formfeed" . #\Page) ("backspace" . #\Backspace)))

(defun read-character (in where)
  (let* ((first (or (take in) (error "~A: missing character" where)))
         (text (token-text in first)))
    (or (when (= 1 (length text)) first)
        (cdr (assoc text *named-characters* :test #'equal))
        (case first
          (#\u (escaped-character (subseq text 1) 16 where))
          (#\o (escaped-character (subseq text 1) 8 where))
          (otherwise (error "~A: unknown character ~A" where text))))))

(defun float-text-p (text start)
  ;; digits, then a fraction, an exponent or both: 1.5, 1e9, 2.5e-3.
  (let* ((mark (position-if (lambda (c) (find c "eE")) text))
         (mantissa (subseq text start (or mark (length text))))
         (dot (position #\. mantissa))
         (whole (subseq mantissa 0 (or dot (length mantissa))))
         (fraction (and dot (subseq mantissa (1+ dot))))
         (exponent (and mark (string-left-trim "+-" (subseq text (1+ mark))))))
    (flet ((digits-p (part) (and (plusp (length part)) (every #'digit-char-p part))))
      (and (or dot mark) (digits-p whole)
           (or (null dot) (digits-p fraction))
           (or (null mark) (digits-p exponent))))))

(defun numeric-token (text start where)
  ;; Only call the host reader after checking the entire decimal syntax.
  (let* ((sign (if (char= (char text 0) #\-) -1 1))
         (slash (position #\/ text))
         (radix-mark (position #\r text :test #'char-equal))
         (hex (and (<= (+ start 2) (length text))
                   (string-equal "0x" text :start2 start :end2 (+ start 2)))))
    (flet ((digits (from to radix)
             (unless (and (< from to)
                          (loop for i from from below to always (digit-char-p (char text i) radix)))
               (error "~A: invalid number ~A" where text))
             (parse-integer text :start from :end to :radix radix)))
      (cond (radix-mark
             ;; N and M are digits in sufficiently large bases.
             (let ((base (digits start radix-mark 10)))
               (unless (and (<= 2 base 36) (char/= (char text start) #\0))
                 (error "~A: invalid radix ~A" where text))
               (* sign (digits (1+ radix-mark) (length text) base))))
            ((char= (char text (1- (length text))) #\N)
             (let ((n (numeric-token (subseq text 0 (1- (length text))) start where)))
               (unless (and (not slash) (integerp n)) (error "~A: invalid BigInt ~A" where text))
               (big-int n)))
            ((char= (char text (1- (length text))) #\M)
             (handler-case (decimal-parts (subseq text 0 (1- (length text))))
               (error () (error "~A: invalid decimal ~A" where text))))
            (hex (* sign (digits (+ start 2) (length text) 16)))
            (slash (let ((denom (digits (1+ slash) (length text) 10)))
                     (when (zerop denom) (error "~A: zero denominator" where))
                     (/ (* sign (digits start slash 10)) denom)))
            ((float-text-p text start)
             (let ((*read-default-float-format* 'double-float)) (read-from-string text)))
            (t (* sign (digits start (length text) (if (char= #\0 (char text start)) 8 10))))))))

(defun symbolic-number (in where)
  (let* ((first (or (take in) (error "~A: missing symbolic number" where)))
         (name (token-text in first)))
    (cond ((equal name "Inf") (egcl-prim:words-double 0 #x7ff00000))
          ((equal name "-Inf") (egcl-prim:words-double 0 #xfff00000))
          ((equal name "NaN") (egcl-prim:words-double 0 #x7ff80000))
          (t (error "~A: invalid symbolic number ~A" where name)))))

(defun read-token (in first where)
  (let* ((text (token-text in first))
         (start (if (find first "+-") 1 0)))
    (cond ((and *fn-arguments* (char= first #\%)) (read-argument text where))
          ((equal text "nil") nil)
          ((equal text "true") :true)
          ((equal text "false") :false)
          ((eql 0 (search "::" text))
           (when (source-edn-p in) (error "~A: invalid EDN keyword" where))
           (namespace-keyword text where))
          ((char= first #\:) (intern (subseq text 1) :evergreen.clojure.keywords))
          ((and (< start (length text)) (digit-char-p (char text start)))
           (numeric-token text start where))
          (t (intern text :evergreen.clojure.names)))))

(defun read-form (in)
  (loop for node = (read-one in) unless (eq node :discard) return node))

(defvar *suppress-tags* nil)

(defun read-conditional (in splicing where)
  ;; Read pairs in order. Tagged literals in foreign branches have no
  ;; reader on this host, but still need to consume exactly one payload.
  (let ((selected nil))
    (loop for c = (skip-space in) do
      (unless c (error "~A: unterminated reader conditional" where))
      (when (char= c #\)) (take in) (return))
      ;; After the first match Clojure still reads the remaining forms
      ;; for syntax, but no longer interprets them as feature/value pairs.
      (let* ((*suppress-tags* (or *suppress-tags* selected))
             (feature (read-one in)))
        (unless (or selected (eq feature :discard))
          (let* ((key (form-value feature))
                 (match (member key (list (keyword-name "egclj") (keyword-name "default"))))
                 (*suppress-tags* (or *suppress-tags* (not match))))
            (unless (keyword-value-p key) (error "~A: expected a feature keyword" where))
            (when (member key (list (keyword-name "else") (keyword-name "none")))
              (error "~A: reserved reader feature" where))
            (when (eql (skip-space in) #\)) (error "~A: missing reader conditional value" where))
            (let ((value (or (read-form in) (error "~A: missing conditional value" where))))
              (when match (setf selected value)))))))
    (cond ((null selected) :discard)
          ((not splicing) selected)
          (t (let ((x (form-value selected)))
               (splice (cond ((vector-form-p x) (vector-form-items x))
                             ((consp x) x)
                             ((eq x :empty) nil)
                             (t (error "~A: expected a sequential value to splice" where)))))))))

(defun read-one (in &optional in-collection)
  (labels ((required (where)
             (or (read-form in) (error "~A: missing quoted form" where)))
           (items (end where)
             (let ((nodes nil))
               (loop for c = (skip-space in) do
                 (unless c (error "~A: expected ~C" where end))
                 (when (char= c end) (take in) (return (nreverse nodes)))
                 ;; A discard may be followed immediately by the closing
                 ;; delimiter. Check it again before reading another form.
                 (let ((node (read-one in t)))
                   (cond ((splice-p node) (dolist (item (splice-items node)) (push item nodes)))
                         ((not (eq node :discard)) (push node nodes))))))))
    (when (skip-space in)
      (let* ((where (location in)) (ch (take in)))
        (when (source-edn-p in)
          (cond ((char= ch #\') (return-from read-one (form (read-token in ch where) where)))
                ((find ch "@`~") (error "~A: invalid EDN character ~C" where ch))
                ((and (char= ch #\#) (not (member (ahead in) '(#\{ #\_ #\#))))
                 (return-from read-one (read-edn-tag in where)))))
        (form (case ch
                (#\( (or (items #\) where) :empty))
                (#\\ (read-character in where))
                (#\' (return-from read-one (prefixed-form where "quote" (required where))))
                (#\` (return-from read-one (syntax-quote (required where))))
                (#\~ (let ((op (if (eql (ahead in) #\@)
                                   (progn (take in) "clojure.core/unquote-splicing")
                                   "clojure.core/unquote")))
                       (return-from read-one (prefixed-form where op (required where)))))
                (#\[ (vector-form (items #\] where)))
                (#\" (read-text in where))
                (#\{ (let ((entries (items #\} where)))
                       (when (oddp (length entries)) (error "~A: missing map value" where))
                       (map-form entries nil)))
                (#\^ (let ((metadata (required where)))
                       (return-from read-one (annotate metadata (required where)))))
                (#\@ (return-from read-one
                       (prefixed-form where "clojure.core/deref" (required where))))
                (#\# (when (and *suppress-tags* (ahead in) (alpha-char-p (ahead in)))
                       (token-text in (take in))
                       (return-from read-one (required where)))
                     (case (take in)
                       (#\u (unless (equal (token-text in #\u) "uuid")
                              (error "~A: unknown reader tag" where))
                            (uuid-literal (form-value (required where))))
                       (#\# (symbolic-number in where))
                       (#\" (read-regex in where))
                       (#\_ (required where) (return-from read-one :discard))
                       (#\? (let ((splicing (eql (ahead in) #\@)))
                              (when splicing
                                (unless in-collection (error "~A: top-level splice" where))
                                (take in))
                              (unless (eql (skip-space in) #\()
                                (error "~A: expected a reader conditional list" where))
                              (take in)
                              (return-from read-one
                                (read-conditional in splicing where))))
                       (#\( (read-function-literal where #'items))
                       (#\{ (map-form (items #\} where) t))
                       (#\' (return-from read-one (prefixed-form where "var" (required where))))
                       (otherwise (error "~A: expected a set, function or Var" where))))
                ((#\) #\] #\}) (error "~A: unexpected ~C" where ch))
                (otherwise (read-token in ch where)))
              where)))))
