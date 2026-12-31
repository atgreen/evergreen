;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.python (:use :cl :evergreen.core)
  (:shadow #:call-method #:file-stream #:*modules*))
(in-package :evergreen.python)

;;; Python marks blocks with indentation. The tokenizer turns changes of
;;; indentation into explicit INDENT and DEDENT tokens. The parser can
;;; then treat a block like a bracketed group.

(defstruct (token (:constructor token (kind value line column)))
  kind value line column)

(defvar *source-name* "<stdin>")

(define-condition incomplete-source (error) ()
  (:report "incomplete input"))

;; A syntax error remembers where it happened so the driver can report
;; it in the same "file:line:column: message" form as the other Lisps.
(define-condition python-syntax-error (error)
  ((message :initarg :message :reader syntax-error-message)
   (line :initarg :line :reader syntax-error-line)
   (column :initarg :column :reader syntax-error-column))
  (:report (lambda (c out)
             (format out "~A:~D:~D: SyntaxError: ~A" *source-name*
                     (syntax-error-line c) (syntax-error-column c)
                     (syntax-error-message c)))))

(defun syntax-fail (line column message &rest args)
  (error 'python-syntax-error :message (apply #'format nil message args)
                              :line line :column column))

(defparameter +operators+
  ;; Longest first, so "**=" wins over "**" and "*".
  (sort (copy-list '("**=" "//=" ">>=" "<<=" "..." "->" ":="
                     "+=" "-=" "*=" "/=" "%=" "&=" "|=" "^=" "@="
                     "==" "!=" "<=" ">=" "**" "//" "<<" ">>"
                     "+" "-" "*" "/" "%" "@" "&" "|" "^" "~" "<" ">"
                     "(" ")" "[" "]" "{" "}" "," ":" ";" "." "="))
        #'> :key #'length))

(defun identifier-start-p (c)
  (or (alpha-char-p c) (char= c #\_) (> (char-code c) 127)))

(defun identifier-char-p (c)
  (or (identifier-start-p c) (digit-char-p c)))

(defun read-number (text i line column)
  ;; Returns the value and the index after the literal.
  (let ((n (length text)))
    (flet ((digits (radix)
             (let ((s i))
               (loop while (and (< i n) (or (digit-char-p (char text i) radix)
                                            (char= (char text i) #\_)))
                     do (incf i))
               (remove #\_ (subseq text s i)))))
      (when (and (< (1+ i) n) (char= (char text i) #\0)
                 (find (char text (1+ i)) "xXoObB"))
        (let ((radix (ecase (char-downcase (char text (1+ i))) (#\x 16) (#\o 8) (#\b 2))))
          (incf i 2)
          (let ((d (digits radix)))
            (when (zerop (length d)) (syntax-fail line column "invalid number literal"))
            (return-from read-number (values (parse-integer d :radix radix) i)))))
      (let ((whole (digits 10)) (fraction nil) (exponent nil))
        (when (and (< i n) (char= (char text i) #\.)
                   (not (and (< (1+ i) n) (identifier-start-p (char text (1+ i))))))
          (incf i)
          (setf fraction (digits 10)))
        (when (and (< i n) (char-equal (char text i) #\e)
                   (< (1+ i) n)
                   (or (digit-char-p (char text (1+ i)))
                       (and (find (char text (1+ i)) "+-") (< (+ i 2) n)
                            (digit-char-p (char text (+ i 2))))))
          (incf i)
          (let ((sign (if (find (char text i) "+-") (string (char text (prog1 i (incf i)))) "")))
            (setf exponent (concatenate 'string sign (digits 10)))))
        (when (and (< i n) (char-equal (char text i) #\j))
          ;; An imaginary literal.
          (return-from read-number
            (values (complex 0d0 (if (or fraction exponent)
                                     (parse-float (if (zerop (length whole)) "0" whole) (or fraction "")
                                                  (or exponent "0"))
                                     (float (parse-integer whole) 1d0)))
                    (1+ i))))
        (when (and (< i n) (identifier-char-p (char text i)))
          (syntax-fail line column "invalid decimal literal"))
        (if (or fraction exponent)
            (values (parse-float (if (zerop (length whole)) "0" whole) (or fraction "")
                                 (or exponent "0"))
                    i)
            (progn
              (when (and (> (length whole) 1) (char= (char whole 0) #\0)
                         (find-if (lambda (c) (char/= c #\0)) whole))
                (syntax-fail line column "leading zeros in decimal integer literals are not permitted"))
              (values (parse-integer whole) i)))))))

(defparameter +infinity+ (egcl-prim:words-double 0 #x7ff00000))
(defparameter +nan+ (egcl-prim:words-double 0 #x7ff80000))

(defun parse-float (whole fraction exponent)
  ;; Exact rational arithmetic, then a single rounding to double. This
  ;; gives the correctly rounded value that CPython also produces.
  (let* ((digits (concatenate 'string whole fraction))
         (scale (- (parse-integer exponent) (length fraction)))
         (value (* (parse-integer digits) (expt 10 scale))))
    (if (> value most-positive-double-float)
        +infinity+
        (coerce value 'double-float))))

(defun read-string (text i line column prefix)
  ;; I points at the opening quote. Returns the string and the next index.
  (let* ((n (length text)) (q (char text i))
         (triple (and (< (+ i 2) n) (char= (char text (1+ i)) q) (char= (char text (+ i 2)) q)))
         (raw (find #\r prefix :test #'char-equal))
         (bytes (find #\b prefix :test #'char-equal))
         (out (make-string-output-stream)))
    (incf i (if triple 3 1))
    (loop
      (when (>= i n) (if triple (error 'incomplete-source)
                         (syntax-fail line column "unterminated string literal")))
      (let ((c (char text i)))
        (cond ((and (char= c q)
                    (or (not triple)
                        (and (< (+ i 2) n) (char= (char text (1+ i)) q) (char= (char text (+ i 2)) q))))
               (incf i (if triple 3 1))
               (return))
              ((and (char= c #\Newline) (not triple))
               (syntax-fail line column "unterminated string literal"))
              ((char= c #\\)
               (incf i)
               (when (>= i n) (error 'incomplete-source))
               (let ((e (char text i)))
                 (incf i)
                 (if raw
                     (progn (write-char #\\ out) (write-char e out))
                     (case e
                       (#\Newline)
                       (#\n (write-char #\Newline out))
                       (#\t (write-char #\Tab out))
                       (#\r (write-char #\Return out))
                       (#\0 (write-char (code-char 0) out))
                       (#\a (write-char (code-char 7) out))
                       (#\b (write-char (code-char 8) out))
                       (#\f (write-char (code-char 12) out))
                       (#\v (write-char (code-char 11) out))
                       ((#\\ #\' #\") (write-char e out))
                       ((#\x #\u #\U)
                        (let* ((width (ecase e (#\x 2) (#\u 4) (#\U 8)))
                               (code (and (<= (+ i width) n)
                                          (parse-integer text :start i :end (+ i width)
                                                              :radix 16 :junk-allowed t))))
                          (unless code (syntax-fail line column "truncated \\~A escape" e))
                          (incf i width)
                          (write-char (code-char code) out)))
                       (otherwise (write-char #\\ out) (write-char e out))))))
              (t (write-char c out) (incf i)))))
    (let ((s (get-output-stream-string out)))
      (values (if bytes (make-py-bytes s) s) i))))

(defun make-py-bytes (s)
  (map '(vector (unsigned-byte 8)) #'char-code s))

(defun tokenize (text)
  "Return a vector of tokens for TEXT, ending with NEWLINE, DEDENTs and EOF.
Signals INCOMPLETE-SOURCE when the text stops inside brackets or a string."
  (let ((tokens (make-array 64 :adjustable t :fill-pointer 0))
        (indents (list 0)) (depth 0) (i 0) (n (length text)) (line 1) (line-start 0)
        (at-line-start t))
    (labels ((emit (kind value col) (vector-push-extend (token kind value line col) tokens))
             (col () (1+ (- i line-start)))
             (newline () (incf line) (setf line-start i)))
      (loop
       (block next
        (when at-line-start
          (setf at-line-start nil)
          ;; Measure indentation. Blank and comment-only lines do not count.
          (let ((width 0))
            (loop while (< i n) do
              (case (char text i)
                (#\Space (incf width))
                (#\Tab (setf width (* 8 (1+ (floor width 8)))))
                (#\Page (setf width 0))
                (otherwise (return)))
              (incf i))
            (cond ((>= i n))
                  ((find (char text i) '(#\Newline #\#))
                   ;; A blank line: skip to the newline and loop again.
                   (loop while (and (< i n) (char/= (char text i) #\Newline)) do (incf i))
                   (when (< i n) (incf i) (newline))
                   (setf at-line-start t)
                   (return-from next))
                  ((char= (char text i) #\Return))
                  ((> width (car indents))
                   (push width indents)
                   (emit :indent nil (col)))
                  ((< width (car indents))
                   (loop while (< width (car indents)) do
                     (pop indents)
                     (emit :dedent nil (col)))
                   (unless (= width (car indents))
                     (syntax-fail line (col) "unindent does not match any outer indentation level"))))))
        (when (>= i n) (return))
        (let ((c (char text i)))
          (cond
            ((char= c #\Newline)
             (incf i)
             (when (zerop depth)
               (emit :newline nil (- (col) 1))
               (setf at-line-start t))
             (newline))
            ((member c '(#\Space #\Tab #\Return #\Page)) (incf i))
            ((char= c #\#)
             (loop while (and (< i n) (char/= (char text i) #\Newline)) do (incf i)))
            ((char= c #\\)
             (if (and (< (1+ i) n) (char= (char text (1+ i)) #\Newline))
                 (progn (incf i 2) (newline))
                 (if (>= (1+ i) n) (error 'incomplete-source)
                     (syntax-fail line (col) "unexpected character after line continuation character"))))
            ((or (digit-char-p c)
                 (and (char= c #\.) (< (1+ i) n) (digit-char-p (char text (1+ i)))))
             (let ((column (col)))
               (multiple-value-bind (value next) (read-number text i line column)
                 (setf i next)
                 (emit :number value column))))
            ((identifier-start-p c)
             (let ((start i) (column (col)))
               (loop while (and (< i n) (identifier-char-p (char text i))) do (incf i))
               (let ((word (subseq text start i)))
                 (if (and (< i n) (find (char text i) "'\"")
                          (<= (length word) 2)
                          (every (lambda (ch) (find ch "rRbBfFuU")) word))
                     (if (find #\f word :test #'char-equal)
                         (let ((start-line line))
                           (multiple-value-bind (value next) (read-string text i line column
                                                                          (remove #\f word :test #'char-equal))
                             (count-lines text i next (lambda () (incf line)) (lambda (p) (setf line-start p)))
                             (setf i next)
                             (vector-push-extend (token :fstring value start-line column) tokens)))
                         (let ((start-line line))
                           (multiple-value-bind (value next) (read-string text i line column word)
                             (count-lines text i next (lambda () (incf line)) (lambda (p) (setf line-start p)))
                             (setf i next)
                             (vector-push-extend (token :string value start-line column) tokens))))
                     (emit :name word column)))))
            ((find c "'\"")
             (let ((column (col)) (start-line line))
               (multiple-value-bind (value next) (read-string text i line column "")
                 (count-lines text i next (lambda () (incf line)) (lambda (p) (setf line-start p)))
                 (setf i next)
                 (vector-push-extend (token :string value start-line column) tokens))))
            (t
             (let ((op (find-if (lambda (op) (and (<= (+ i (length op)) n)
                                                  (string= op text :start2 i :end2 (+ i (length op)))))
                                +operators+)))
               (unless op (syntax-fail line (col) "invalid character '~A'" c))
               (cond ((find op '("(" "[" "{") :test #'string=) (incf depth))
                     ((find op '(")" "]" "}") :test #'string=)
                      (when (zerop depth) (syntax-fail line (col) "unmatched '~A'" op))
                      (decf depth)))
               (emit :op op (col))
               (incf i (length op))))))))
      (when (plusp depth) (error 'incomplete-source))
      (when (and (plusp (length tokens))
                 (not (member (token-kind (aref tokens (1- (length tokens)))) '(:newline :dedent))))
        (emit :newline nil (col)))
      (loop while (cdr indents) do (pop indents) (emit :dedent nil 1))
      (emit :eof nil (col))
      tokens)))

(defun count-lines (text start end incf-line set-start)
  (loop for p from start below end
        when (char= (char text p) #\Newline)
          do (funcall incf-line) (funcall set-start (1+ p))))
