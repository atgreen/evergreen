;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.scheme.names (:use))
(defpackage :evergreen.scheme (:use :cl :evergreen.core))
(in-package :evergreen.scheme)

;; Distinct from the empty list and from any identifier in the program.
(defparameter +false+ :false)
(defparameter +true+ :true)

;; A source is a vector, and its fields are macros over SVREF. TAKE and
;; AHEAD run once for every character read and touch a handful of
;; fields each; a structure accessor is a call, and SVREF is not.
;; TEXT, when present, holds characters read ahead from STREAM, from AT
;; up to END. Only a source that nothing else reads, and that never
;; waits on a person, has one. READING is true from the first character
;; of a datum until the outermost READ-FORM returns, and chooses the
;; prompt for a line that continues one.
(macrolet ((fields (&rest names)
             `(progn
                ,@(loop for name in names for index from 0
                        collect `(defmacro ,(intern (format nil "SOURCE-~A" name)) (source)
                                   (list 'svref source ,index))))))
  (fields stream name paths script line column previous-cr pending-sharp fold-case
          prompt prompted text at end reading))

(defun make-source (&key stream name paths script fold-case prompt text)
  (vector stream name paths script 1 1 nil nil fold-case prompt 0 text 0 0 nil))

(defun prompt-line (input)
  (when (and (source-prompt input) (/= (source-prompted input) (source-line input)))
    (setf (source-prompted input) (source-line input))
    ;; The rest of an entry that was pasted, or sent whole by an editor,
    ;; is already waiting. Asking for each of its lines would be noise.
    (unless (and (source-reading input) (listen (source-stream input)))
      (funcall (source-prompt input) (source-reading input)))))

;; A position costs three words until something asks for its text. Most
;; of what READ returns is never asked.
(defstruct (spot (:constructor spot (name line column))) name line column)

(defun spot-text (spot)
  (if (spot-p spot)
      (format nil "~A:~D:~D" (spot-name spot) (spot-line spot) (spot-column spot))
      spot))

(defstruct (syntax (:constructor %make-syntax (value spot paths))) value spot paths)

(declaim (inline make-syntax))
(defun make-syntax (&key value location paths)
  (%make-syntax value location paths))

(defun syntax-location (node)
  (let ((spot (syntax-spot node)))
    (if (spot-p spot) (setf (syntax-spot node) (spot-text spot)) spot)))

(defun identifier (name)
  (intern name :evergreen.scheme.names))

(defun source-location (input)
  (spot (source-name input) (source-line input) (source-column input)))

(defun buffered-p (input)
  ;; True when a character is waiting in the buffer, after filling it.
  (or (< (source-at input) (source-end input))
      (let ((count (read-sequence (source-text input) (source-stream input))))
        (setf (source-at input) 0 (source-end input) count)
        (plusp count))))

(defun ahead (input)
  (when (source-prompt input) (prompt-line input))
  (cond ((source-pending-sharp input) #\#)
        ((source-text input)
         (and (buffered-p input) (schar (source-text input) (source-at input))))
        (t (peek-char nil (source-stream input) nil nil))))

(defun take (input)
  (when (source-prompt input) (prompt-line input))
  (let ((ch (cond ((source-pending-sharp input)
                   (setf (source-pending-sharp input) nil) #\#)
                  ((source-text input)
                   (and (buffered-p input)
                        (let ((at (source-at input)))
                          (setf (source-at input) (1+ at))
                          (schar (source-text input) at))))
                  (t (read-char (source-stream input) nil nil)))))
    ;; Preserve the original characters in strings. Count CRLF once.
    (cond ((or (eql ch #\Newline) (eql ch #\Return))
           (unless (and (source-previous-cr input) (eql ch #\Newline))
             (incf (source-line input)))
           (setf (source-column input) 1))
          (ch (incf (source-column input))))
    (setf (source-previous-cr input) (eql ch #\Return))
    ch))

(defun space-p (ch)
  (case ch ((#\Space #\Tab #\Return #\Newline) t)))

(defun skip-block (input location)
  (loop with depth = 1 while (plusp depth)
        for ch = (take input) do
          (cond ((null ch) (error "~A: unterminated block comment" (spot-text location)))
                ((and (char= ch #\#) (eql (ahead input) #\|)) (take input) (incf depth))
                ((and (char= ch #\|) (eql (ahead input) #\#)) (take input) (decf depth)))))

(defun skip-line (input)
  (loop for c = (take input) until (or (null c) (eql c #\Return) (eql c #\Newline))))

(defun skip-space (input)
  (loop for ch = (ahead input) do
    (cond ((space-p ch) (take input))
          ((eql ch #\;) (skip-line input))
          ((and (eql ch #\#) (not (source-pending-sharp input)))
           (let ((location (source-location input)))
             (take input)
             (case (ahead input)
               (#\! (take input)
                    (if (and (source-script input) (= (source-line input) 1)
                             (= (source-column input) 3) (eql (ahead input) #\/))
                        (skip-line input)
                        (let ((directive (token-text input #\!)))
                          (cond ((equal directive "!fold-case") (setf (source-fold-case input) t))
                                ((equal directive "!no-fold-case") (setf (source-fold-case input) nil))
                                (t (error "~A: unknown reader directive" (spot-text location)))))))
               (#\| (take input) (skip-block input location))
               (#\; (take input)
                    (unless (read-form input) (error "~A: expected a commented datum" (spot-text location))))
               (otherwise
                (decf (source-column input))
                (setf (source-pending-sharp input) t)
                (return ch)))))
          (t (return ch)))))

(defun hexadecimal-escape (input location)
  (loop with value = 0
        for count from 0 for ch = (take input)
        for digit = (and ch (digit-char-p ch 16))
        do (cond ((and (eql ch #\;) (plusp count))
                  (return (or (ignore-errors (scalar-character value))
                              (error "~A: invalid scalar escape" (spot-text location)))))
                 ((and digit (<= value #x10ffff)) (setf value (+ (* 16 value) digit)))
                 (t (error "~A: invalid hexadecimal escape" (spot-text location))))))

(defun continued-line (input first location)
  (let ((end first))
    (loop while (member end '(#\Tab #\Space)) do (setf end (take input)))
    (unless (member end '(#\Return #\Newline)) (error "~A: expected line ending" (spot-text location)))
    (when (and (eql end #\Return) (eql (ahead input) #\Newline)) (take input))
    (loop while (member (ahead input) '(#\Tab #\Space)) do (take input))))

(defun delimited-text (input end location)
  (with-output-to-string (out)
    (loop for ch = (take input) do
      (cond ((null ch) (error "~A: missing closing ~C" (spot-text location) end))
            ((char= ch end) (return))
            ((char= ch #\\)
             (let ((escape (take input)))
               (if (and (char= end #\") (space-p escape))
                   (continued-line input escape location)
                   (write-char (case escape
                                 (#\a (code-char 7)) (#\b (code-char 8))
                                 (#\n #\Newline) (#\t #\Tab) (#\r #\Return)
                                 (#\x (hexadecimal-escape input location))
                                 ((#\" #\| #\\) escape)
                                 (otherwise (error "~A: invalid escape" (spot-text location))))
                               out))))
            (t (write-char ch out))))))

(defparameter *character-names*
  '(("alarm" . 7) ("backspace" . 8) ("delete" . 127) ("escape" . 27)
    ("newline" . 10) ("null" . 0) ("return" . 13) ("space" . 32) ("tab" . 9)))

(defun scalar-character (code)
  (unless (and (integerp code) (<= 0 code #x10ffff) (not (<= #xd800 code #xdfff)))
    (error "invalid Unicode scalar value"))
  (code-char code))

(defun delimiter-p (ch)
  (case ch ((nil #\Space #\Tab #\Return #\Newline #\( #\) #\; #\" #\| #\' #\` #\,) t)))

(defun token-text (input first)
  (with-output-to-string (out)
    (write-char first out)
    (loop for ch = (ahead input)
          until (delimiter-p ch)
          do (write-char (take input) out))))

(defun numeric-digits (text start end radix)
  (and (< start end)
       (loop for i from start below end always (digit-char-p (char text i) radix))
       (parse-integer text :start start :end end :radix radix)))

(defun signed-integer (text start radix)
  (let ((sign (and (< start (length text)) (find (char text start) "+-"))))
    (let ((n (numeric-digits text (if sign (1+ start) start) (length text) radix)))
      (when n (if (eql sign #\-) (- n) n)))))

(defun exponent-marker-p (ch)
  (find ch "esfdl" :test #'char-equal))

(defun real-component (text radix exactness)
  (let ((end (length text)))
    (when (and (= end 6) (find (char text 0) "+-") (not (eql exactness #\e)))
      (let ((sign (if (eql (char text 0) #\-) #x80000000 0)))
        (cond ((string-equal text "inf.0" :start1 1)
               (return-from real-component (egcl-prim:words-double 0 (logior sign #x7ff00000))))
              ((string-equal text "nan.0" :start1 1)
               (return-from real-component (egcl-prim:words-double 0 (logior sign #x7ff80000)))))))
    (let* ((sign (and (plusp end) (find (char text 0) "+-")))
           (begin (if sign 1 0))
           (slash (position #\/ text :start begin))
           (dot (position #\. text :start begin))
           (exp (and (= radix 10) (position-if #'exponent-marker-p text :start begin)))
           (magnitude
             (cond
               (slash
                (let ((num (numeric-digits text begin slash radix))
                      (den (numeric-digits text (1+ slash) end radix)))
                  (and num den (plusp den) (/ num den))))
               ((or dot exp)
                (let* ((limit (or exp end))
                       (power (if exp (signed-integer text (1+ exp) 10) 0))
                       (digits (remove #\. (subseq text begin limit)))
                       (n (numeric-digits digits 0 (length digits) 10)))
                  ;; A short malformed token must not allocate an enormous
                  ;; bignum while the reader scales the significand.
                  (and (= radix 10) power n (<= (abs power) 100000)
                       (or (not dot) (and (< dot limit) (= 1 (count #\. text))))
                       (* n (expt 10 (- power (if dot (- limit dot 1) 0)))))))
               (t (numeric-digits text begin end radix)))))
      (when magnitude
        (let ((n (if (or (eql exactness #\i) (and (not exactness) (or dot exp)))
                     (float magnitude 1d0) magnitude)))
          (if (eql sign #\-) (- n) n))))))

(defun component-sign (sign exactness)
  (let ((one (if (eql exactness #\i) 1d0 1)))
    (if (eql sign #\-) (- one) one)))

(defun rectangular-number (x y)
  ;; An exact imaginary zero denotes a real even when X is inexact.
  (if (eql y 0) x (complex x y)))

(defun polar-number (radius angle)
  (if (eql angle 0) radius
      (let ((theta (float angle 1d0)))
        (complex (* radius (cos theta)) (* radius (sin theta))))))

(defun read-number (text &optional (radix 10))
  ;; Build a rational first so #e decimals retain all digits and division
  ;; of two integer literals never needs a floating-point intermediate.
  (let ((start 0) (base nil) (exactness nil) (end (length text)))
    (loop while (and (< (1+ start) end) (char= #\# (char text start))) do
      (let ((prefix (char-downcase (char text (1+ start)))))
        (cond ((and (not exactness) (find prefix "ei")) (setf exactness prefix))
              ((and (not base) (find prefix "boxd"))
               (setf base (case prefix (#\b 2) (#\o 8) (#\x 16) (#\d 10))))
              (t (return-from read-number nil))))
      (incf start 2))
    (when base (setf radix base))
    (when (>= start end) (return-from read-number nil))
    (flet ((component (first last)
             (real-component (subseq text first last) radix exactness)))
      (let ((at (position #\@ text :start start)))
        (cond
          (at
           (let ((radius (component start at)) (angle (component (1+ at) end)))
             (when (and radius angle) (polar-number radius angle))))
          ((char-equal (char text (1- end)) #\i)
           ;; The sign before the imaginary component is mandatory. A
           ;; sign inside a decimal exponent belongs to that exponent.
           (let ((split (loop for i from (1+ start) below (1- end)
                              when (and (find (char text i) "+-")
                                        (not (and (= radix 10)
                                                  (exponent-marker-p (char text (1- i))))))
                                return i)))
             (let* ((pos (or split start))
                    (x (if split (component start pos) 0))
                    (unit (= (+ pos 2) end))
                    (y (if unit
                           (component-sign (char text pos) exactness)
                           (component pos (1- end)))))
               (when (and x y (find (char text pos) "+-")) (rectangular-number x y)))))
          (t (component start end)))))))

(defun read-character (input location)
  (take input)
  (let ((first (take input)))
    (unless first (error "~A: missing character" (spot-text location)))
    (if (or (delimiter-p first) (delimiter-p (ahead input))) first
        (let* ((name (token-text input first))
               (code (or (cdr (assoc name *character-names* :test #'string-equal))
                         (and (char-equal first #\x)
                              (numeric-digits name 1 (length name) 16)))))
          (or (and code (ignore-errors (scalar-character code)))
              (error "~A: invalid character ~A" (spot-text location) name))))))

(defun token-value (text location)
  (cond ((and (char= (char text 0) #\#) (member text '("#f" "#false") :test #'string-equal)) +false+)
        ((and (char= (char text 0) #\#) (member text '("#t" "#true") :test #'string-equal)) +true+)
        ((equal text ".") :dot)
        ((and (find (char text 0) "+-.#0123456789") (read-number text)))
        ((find (char text 0) "#0123456789") (error "~A: invalid literal ~A" (spot-text location) text))
        (t (identifier text))))

(defstruct datum-label target)
(defvar *datum-labels*)

;; The second value says whether the form used a label, and so whether
;; it can share structure or contain a cycle.
(defun read-form (input)
  (let ((*datum-labels* nil) (outermost (not (source-reading input))))
    (let ((form (unwind-protect (read-graph input)
                  (when outermost (setf (source-reading input) nil)))))
      (values form (and *datum-labels* t)))))

(defun read-graph (input)
  ;; NIL marks EOF. Even an empty list has a syntax node. Keep the
  ;; dotted tail as a node so the binder can locate a rest parameter.
  (labels ((required (location)
             (or (form nil) (error "~A: expected a datum" (spot-text location))))
           (labelled (location)
             (let ((id 0))
               (loop for ch = (ahead input) while (and ch (digit-char-p ch))
                     do (setf id (+ (* 10 id) (digit-char-p (take input)))))
               (case (take input)
                 (#\# (or (and *datum-labels* (gethash id *datum-labels*)) (error "~A: unknown label" (spot-text location))))
                 (#\= (unless *datum-labels* (setf *datum-labels* (make-hash-table)))
                      (when (gethash id *datum-labels*) (error "~A: duplicate label" (spot-text location)))
                      (let* ((label (setf (gethash id *datum-labels*) (make-datum-label)))
                             (value (syntax-value (required location))))
                        (when (and (datum-label-p value) (null (datum-label-target value)))
                          (error "~A: unresolved label" (spot-text location)))
                        (setf (datum-label-target label) value)))
                 (otherwise (error "~A: malformed label" (spot-text location))))))
           (items (location &optional vector)
             (let ((result nil))
               (loop for ch = (skip-space input) do
                 (unless ch (error "~A: missing closing parenthesis" (spot-text location)))
                 (when (char= ch #\)) (take input) (return (nreverse result)))
                 (let ((item (form t)))
                   (when (eq (syntax-value item) :dot)
                     (when (or vector (null result)) (error "~A: unexpected dot" (syntax-location item)))
                     (let ((tail (required (syntax-spot item))))
                       (unless (eql (skip-space input) #\))
                         (error "~A: expected closing parenthesis" (spot-text (source-location input))))
                       (take input)
                       (return (nreconc result tail))))
                   (push item result)))))
           (form (allow-dot)
             (when (skip-space input)
               (setf (source-reading input) t)
               (let* ((location (source-location input))
                      (ch (take input))
                      (value
                        (case ch
                          (#\( (items location))
                          (#\) (error "~A: unexpected closing parenthesis" (spot-text location)))
                          (#\" (delimited-text input ch location))
                          (#\#
                           (cond
                             ((eql (ahead input) #\\) (read-character input location))
                             ((and (ahead input) (digit-char-p (ahead input))) (labelled location))
                             ((eql (ahead input) #\()
                              (take input) (coerce (items location t) 'simple-vector))
                             (t
                               (let ((text (token-text input ch)))
                                 (if (and (string-equal text "#u8") (eql (ahead input) #\())
                                     (progn
                                       (take input)
                                       (let ((bytes (mapcar #'syntax-value (items location t))))
                                         (unless (every (lambda (n) (typep n '(unsigned-byte 8))) bytes)
                                           (error "~A: invalid bytevector" (spot-text location)))
                                         (make-array (length bytes) :element-type '(unsigned-byte 8)
                                                     :initial-contents bytes)))
                                     (token-value text location))))))
                          (#\| (identifier (delimited-text input ch location)))
                          ((#\' #\` #\,)
                           (let ((word (case ch
                                         (#\' "quote")
                                         (#\` "quasiquote")
                                         (t (if (eql (ahead input) #\@)
                                                (progn (take input) "unquote-splicing")
                                                "unquote")))))
                             (list (make-syntax :value (identifier word) :location location)
                                   (required location))))
                          (otherwise
                           (let ((token (token-text input ch)))
                             (token-value (if (source-fold-case input)
                                              (fold-identifier token) token)
                                          location))))))
                 (when (and (eq value :dot) (not allow-dot))
                   (error "~A: unexpected dot" (spot-text location)))
                 (make-syntax :value value :location location :paths (source-paths input))))))
    (form nil)))
