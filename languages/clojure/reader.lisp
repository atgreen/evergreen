;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.clojure.names (:use))
(defpackage :evergreen.clojure.keywords (:use))
(defpackage :evergreen.clojure (:use :cl :evergreen.core))
(in-package :evergreen.clojure)

(defstruct source stream name (line 1) (column 1) edn-p data-p options (conditionals :allow) features
  ;; An interactive session is prompted once for each line it reads.
  ;; STARTED says the form being read already has text on earlier lines.
  prompt (prompted 0) started)
(defstruct (form (:constructor form (value location))) value location metadata)
;; A runtime Var cell is a host list too. Keep it distinct from a list
;; of reader nodes when a macro or eval embeds the Var itself.
(defstruct (var-literal (:constructor var-literal (cell))) cell)
(defstruct (map-form (:constructor map-form (items set-p))) items set-p)
(defstruct (vector-form (:constructor vector-form (items))) items)
(defstruct (splice (:constructor splice (items))) items)
(defstruct (reader-conditional (:constructor reader-conditional (form splicing))) form splicing)
(defstruct (tagged-literal (:constructor tagged-literal (tag form))) tag form)

(defun new-reader-conditional (form splicing)
  (unless (member splicing '(:true :false)) (error "expected a boolean splicing flag"))
  (reader-conditional form splicing))

(defun new-tagged-literal (tag form)
  (unless (or (null tag) (name-p tag)) (error "expected a tag symbol"))
  (tagged-literal tag form))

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
          ((eql c #\;) (loop for x = (take in) until (member x '(nil #\Newline #\Return))))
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

(defun numeric-token (text start where)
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
            ((find-if (lambda (c) (find c ".Ee")) text)
             ;; Read the entire decimal token without accepting host reader
             ;; syntax or parse-double's optional Java type suffixes.
             (let ((value (unsigned-double text start (length text))))
               (unless value (error "~A: invalid number ~A" where text))
               (if (minusp sign) (- value) value)))
            (t (* sign (digits start (length text) (if (char= #\0 (char text start)) 8 10))))))))

(defun box-float (value)
  (cond ((typep value 'double-float)
         (egcl-prim:words-double (egcl-prim:double-low value) (egcl-prim:double-high value)))
        ((typep value 'single-float) (egcl-prim:bits-single (egcl-prim:single-bits value)))
        (t value)))

(defparameter *symbolic-numbers*
  (list (cons "Inf" (egcl-prim:words-double 0 #x7ff00000))
        (cons "-Inf" (egcl-prim:words-double 0 #xfff00000))
        (cons "NaN" (egcl-prim:words-double 0 #x7ff80000))))

(defun symbolic-number (in where)
  (let* ((first (or (take in) (error "~A: missing symbolic number" where)))
         (name (token-text in first))
         (value (cdr (assoc name *symbolic-numbers* :test #'equal))))
    (unless value (error "~A: invalid symbolic number ~A" where name))
    (if (or (source-data-p in) (source-edn-p in)) value (box-float value))))

(defun validate-edn-name (in text where)
  (let* ((name (if (char= (char text 0) #\:) (subseq text 1) text))
         (slash (position #\/ name :from-end t)))
    ;; The last slash controls token validity. The first one still
    ;; separates the namespace from the name in the resulting value.
    (when (or (zerop (length name)) (search "::" text)
              (char= (char name (1- (length name))) #\:)
              (and (> (length name) 1) (char= (char name 0) #\/))
              (and slash (plusp slash)
                   (or (char= (char name (1- slash)) #\:)
                       (if (= slash (1- (length name)))
                           (char/= (char name (1- slash)) #\/)
                           (digit-char-p (char name (1+ slash))))))
              (and (ahead in) (find (ahead in) "@~`")))
      (error "~A: invalid EDN token ~A" where text))))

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
          ((and (< start (length text)) (digit-char-p (char text start)))
           (numeric-token text start where))
          (t
           (when (source-edn-p in) (validate-edn-name in text where))
           (if (char= first #\:) (keyword-name (subseq text 1)) (clojure-name text))))))

(defun read-form (in)
  (loop for node = (read-one in) unless (eq node :discard) return node))

(defun read-map-prefix (in where)
  (let ((auto (eql (ahead in) #\:)))
    (when auto
      (when (source-edn-p in) (error "~A: automatic namespaces are not EDN" where))
      (take in))
    (loop while (space-p (ahead in)) do (take in))
    (let* ((implicit (eql (ahead in) #\{))
           (prefix (unless implicit
                    (let ((first (or (take in) (error "~A: missing map namespace" where))))
                      (read-token in first where)))))
      (unless (or (and auto implicit)
                  (and (name-p prefix) (not (name-namespace prefix))))
        (error "~A: invalid map namespace" where))
      (loop while (space-p (ahead in)) do (take in))
      (unless (eql (take in) #\{) (error "~A: expected a map" where))
      (if auto (map-namespace-alias prefix where) (symbol-name prefix)))))

(defun qualified-map (prefix entries where)
  (when (oddp (length entries)) (error "~A: missing map value" where))
  (loop for (key) on entries by #'cddr for item = (form-value key)
        when (ident-p item) do
    (let ((ns (name-namespace item)))
      (when (or (null ns) (equal ns "_"))
        (setf (form-value key)
              (make-name (keyword-value-p item) (unless ns prefix) (unqualified-name item))))))
  (map-form entries nil))

(defvar *suppress-tags* nil)

(defun read-conditional (in splicing where)
  (unless (source-conditionals in)
    (error "~A: reader conditional not allowed" where))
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
                 (match (or (member key (list (keyword-name "egclj") (keyword-name "default")))
                            (has-entry (source-features in) key)))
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
                ((and (char= ch #\#) (not (member (ahead in) '(#\{ #\_ #\# #\:))))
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
                (#\^ (let* ((metadata (required where)) (target (required where))
                            (value (form-value target)))
                       (when (and (source-edn-p in)
                                  (not (or (name-p value) (consp value) (eq value :empty)
                                           (vector-form-p value) (map-form-p value)
                                           (pvec-p value) (pmap-p value) (seq-p value))))
                         (error "~A: EDN value cannot carry metadata" where))
                       (return-from read-one (annotate metadata target))))
                (#\@ (return-from read-one
                       (prefixed-form where "clojure.core/deref" (required where))))
                (#\# (when (and *suppress-tags* (ahead in) (alpha-char-p (ahead in)))
                       (let* ((tag (token-text in (take in))) (payload (required where)))
                         (return-from read-one
                           (if (eq *suppress-tags* :preserve)
                               (form (tagged-literal (clojure-name tag) (quoted-data payload)) where)
                               payload))))
                     (case (take in)
                       (#\i (unless (equal (token-text in #\i) "inst")
                              (error "~A: unknown reader tag" where))
                            (source-instant (form-value (required where))))
                       (#\u (unless (equal (token-text in #\u) "uuid")
                              (error "~A: unknown reader tag" where))
                            (uuid-literal (form-value (required where))))
                       (#\# (symbolic-number in where))
                       (#\: (let ((prefix (read-map-prefix in where)))
                              (qualified-map prefix (items #\} where) where)))
                       (#\" (read-regex in where))
                       (#\_ (let ((discarded (required where)))
                              (when (source-edn-p in) (quoted-data discarded))
                              (return-from read-one :discard)))
                       (#\? (let ((splicing (eql (ahead in) #\@))
                                  (preserve (eq (source-conditionals in) :preserve)))
                              (when splicing
                                (unless (or preserve in-collection) (error "~A: top-level splice" where))
                                (take in))
                              (unless (eql (skip-space in) #\()
                                (error "~A: expected a reader conditional list" where))
                              (take in)
                              ;; Preserve the whole list as data, including tags that
                              ;; belong to another platform. Do not select or splice.
                              (when preserve
                                (let* ((*suppress-tags* :preserve)
                                       (body (persistent-list (mapcar #'quoted-data (items #\) where)))))
                                  (return-from read-one
                                    (form (reader-conditional body (if splicing :true :false)) where))))
                              (return-from read-one
                                (read-conditional in splicing where))))
                       (#\( (read-function-literal where #'items))
                       (#\{ (map-form (items #\} where) t))
                       (#\' (return-from read-one (prefixed-form where "var" (required where))))
                       (otherwise (error "~A: expected a set, function or Var" where))))
                ((#\) #\] #\}) (error "~A: unexpected ~C" where ch))
                (otherwise (read-token in ch where)))
              where)))))

;; The public reader returns data. It never sends the form to the compiler.
(defun read-data (stream options required eof)
  (unless (and (streamp stream) (input-stream-p stream))
    (error "read expects an input stream"))
  (when (and options (not (and (pmap-p options) (not (pmap-set-p options)))))
    (error "expected a reader options map"))
  (let ((features (lookup options (keyword-name "features"))))
    (when (and features (not (and (pmap-p features) (pmap-set-p features))))
      (error "expected a set of reader features"))
    (let* ((mode (lookup options (keyword-name "read-cond")))
           (in (make-source :name "<read>" :stream stream :features features :data-p t
                            :conditionals (cond ((eq mode (keyword-name "allow")) :allow)
                                                ((eq mode (keyword-name "preserve")) :preserve))))
           (node (read-form in)))
      (cond (node (quoted-data node))
            (required (error "EOF while reading"))
            (t eof)))))

(defun read-with-options (options stream)
  (let ((eof (lookup options (keyword-name "eof") (keyword-name "eofthrow"))))
    (read-data stream options (eq eof (keyword-name "eofthrow")) eof)))

(defun core-read-string (options-or-text &optional (text nil supplied))
  (let ((value (if supplied text options-or-text)))
    (unless (stringp value) (error "read-string expects a string"))
    (with-input-from-string (stream value)
      (read-with-options (when supplied options-or-text) stream))))

(defun core-read (&rest args)
  (case (length args)
    (0 (read-with-options nil (current-input)))
    (1 (read-with-options nil (first args)))
    (2 (read-with-options (first args) (second args)))
    ((3 4)
     ;; The recursive flag relates to the JVM reader macro stack.
     ;; A native call always reads one form from the supplied stream.
     (unless (and (member (second args) '(nil :false :true))
                  (member (fourth args) '(nil :false :true)))
       (error "expected boolean reader flags"))
     (read-data (first args) nil (eq (second args) :true) (third args)))
    (otherwise (error "invalid number of arguments to read"))))
