;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Character and string functions for the sequence library.
;;; Case folding uses the Unicode pairs in case-table.lisp.

(defun %char-int (c) (char-code c))

;;; CHARACTER: a character designator (CLHS 13.1.12).
(defun %character (x)
  (cond ((characterp x) x)
        ((and (stringp x) (= (length x) 1)) (char x 0))
        ((and (symbolp x) (= (length (symbol-name x)) 1)) (char (symbol-name x) 0))
        (t (error 'type-error :datum x :expected-type '(or character (string 1) symbol)))))

(defun %upper-case-p (c) (not (eq (%char-downcase c) c)))
(defun %lower-case-p (c) (not (eq (%char-upcase c) c)))
(defun %both-case-p (c) (or (%upper-case-p c) (%lower-case-p c)))

;;; Letters without case beyond Latin-1 need a Unicode category table.
(defun %alpha-char-p (c)
  (let ((code (char-code c)))
    (or (typep code '(integer 65 90)) (typep code '(integer 97 122))
        (and (> code 127) (or (eq code 170) (eq code 186) (%both-case-p c))))))

(defun %alphanumericp (c)
  (or (typep (char-code c) '(integer 48 57)) (%alpha-char-p c)))

(defun %graphic-char-p (c)
  (let ((code (char-code c)))
    (or (typep code '(integer 32 126)) (> code 159))))

(defun %standard-char-p (c)
  (let ((code (char-code c)))
    (or (typep code '(integer 32 126)) (eq code 10))))

(defun %digit-char (weight &optional (radix 10))
  (%require (typep radix '(integer 2 36)))
  (if (and (typep weight '(integer 0 35)) (< weight radix))
      (char "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" weight)
      nil))

;;; Names follow SBCL for the semi-standard and ASCII control characters.
(defun %char-names ()
  '((0 . "Nul") (1 . "Soh") (2 . "Stx") (3 . "Etx") (4 . "Eot") (5 . "Enq")
    (6 . "Ack") (7 . "Bel") (8 . "Backspace") (9 . "Tab") (10 . "Newline")
    (11 . "Vt") (12 . "Page") (13 . "Return") (14 . "So") (15 . "Si")
    (16 . "Dle") (17 . "Dc1") (18 . "Dc2") (19 . "Dc3") (20 . "Dc4")
    (21 . "Nak") (22 . "Syn") (23 . "Etb") (24 . "Can") (25 . "Em")
    (26 . "Sub") (27 . "Esc") (28 . "Fs") (29 . "Gs") (30 . "Rs") (31 . "Us")
    (32 . "Space") (127 . "Rubout")
    ;; The C1 controls, unnamed ones in hexadecimal, and no-break space.
    (128 . "U80") (129 . "U81") (130 . "Break-Permitted") (131 . "No-Break-Permitted")
    (132 . "U84") (133 . "Next-Line") (134 . "Start-Selected-Area")
    (135 . "End-Selected-Area") (136 . "Character-Tabulation-Set")
    (137 . "Character-Tabulation-With-Justification") (138 . "Line-Tabulation-Set")
    (139 . "Partial-Line-Forward") (140 . "Partial-Line-Backward")
    (141 . "Reverse-Linefeed") (142 . "Single-Shift-Two") (143 . "Single-Shift-Three")
    (144 . "Device-Control-String") (145 . "Private-Use-One") (146 . "Private-Use-Two")
    (147 . "Set-Transmit-State") (148 . "Cancel-Character") (149 . "Message-Waiting")
    (150 . "Start-Guarded-Area") (151 . "End-Guarded-Area") (152 . "Start-String")
    (153 . "U99") (154 . "Single-Character-Introducer")
    (155 . "Control-Sequence-Introducer") (156 . "String-Terminator")
    (157 . "Operating-System-Command") (158 . "Privacy-Message")
    (159 . "Application-Program-Command") (160 . "NO-BREAK_SPACE")))

;;; Other names the reader and NAME-CHAR accept.
(defun %char-aliases ()
  '((0 . "Null") (7 . "Bell") (8 . "Bs") (10 . "Linefeed") (10 . "Lf") (12 . "Ff")
    (13 . "Cr") (27 . "Escape") (32 . "Sp") (127 . "Delete") (127 . "Del")))

;;; SBCL's names for the C1 controls, #x80 to #x9F. NIL keeps UXX.
(defvar *c1-names*
  #(nil nil "Break-Permitted" "No-Break-Permitted" nil "Next-Line" "Start-Selected-Area"
    "End-Selected-Area" "Character-Tabulation-Set" "Character-Tabulation-With-Justification"
    "Line-Tabulation-Set" "Partial-Line-Forward" "Partial-Line-Backward" "Reverse-Linefeed"
    "Single-Shift-Two" "Single-Shift-Three" "Device-Control-String" "Private-Use-One"
    "Private-Use-Two" "Set-Transmit-State" "Cancel-Character" "Message-Waiting"
    "Start-Guarded-Area" "End-Guarded-Area" "Start-String" nil "Single-Character-Introducer"
    "Control-Sequence-Introducer" "String-Terminator" "Operating-System-Command"
    "Privacy-Message" "Application-Program-Command"))

;;; As SBCL: the control names above; beyond ASCII the Unicode name, with
;;; underscores for spaces (NO-BREAK_SPACE), or else UXXXX. Printing ASCII
;;; characters have no name.
(defun %char-name (c)
  (let* ((code (char-code c))
         (entry (%assoc-scan (lambda (x) (eq x code)) (%char-names) nil nil nil)))
    (cond (entry (cdr entry))
          ((< code 128) nil)
          ((< code 160) (or (svref *c1-names* (- code 128)) (format nil "U~X" code)))
          (t (or (egcl-prim:foreign-operation 21 0 code) (format nil "U~X" code))))))

(defun %name-char (name)
  (let* ((text (string name))
         (entry (%assoc-scan (lambda (s) (%string-equal s text)) (%char-names) nil t nil)))
    (unless entry
      (setf entry (%assoc-scan (lambda (s) (%string-equal s text)) (%char-aliases) nil t nil)))
    (cond (entry (code-char (car entry)))
          ((zerop (length text)) nil)
          ;; U+XXXX and UXXXX spell a code point in hexadecimal.
          ((and (> (length text) 1) (%char-equal (char text 0) #\U))
           (let* ((start (if (eq (char text 1) #\+) 2 1))
                  (code (%parse-hex text start)))
             (if code (code-char code) (%unicode-name-char text))))
          (t (%unicode-name-char text)))))

(defun %unicode-name-char (text)
  ;; A C1 control's name, or any Unicode name, ignoring case.
  (let ((c1 (position text *c1-names* :test (lambda (a b) (and b (%string-equal a b))))))
    (if c1
        (code-char (+ 128 c1))
        ;; The Unicode helper reads a contiguous payload.
        (let ((code (egcl-prim:foreign-operation 21 1 (coerce text 'simple-string))))
          (if code (code-char code) nil)))))

(defun %parse-hex (text start)
  (let ((n (length text)) (value 0))
    (if (eq start n)
        nil
        (progn
          (loop while (< start n) do
            (let ((digit (digit-char-p (char text start) 16)))
              (unless digit (return-from %parse-hex nil))
              (setf value (+ (* value 16) digit))
              (setf start (+ start 1))))
          (if (< value 1114112) value nil)))))

;;; Character comparisons. ORDER is :=, :/=, :<, :>, :<= or :>=.
(defun %char-key (c fold)
  (if fold (char-code (%char-upcase c)) (char-code c)))

(defun %char-relation (order fold first more)
  (let ((x (%char-key first fold)))
    (if (eq order :/=)
        (let ((seen (list x)))
          (loop while more do
            (let ((y (%char-key (car more) fold)))
              (when (%member y seen) (return-from %char-relation nil))
              (setf seen (cons y seen)))
            (setf more (cdr more)))
          t)
        (progn
          (loop while more do
            (let ((y (%char-key (car more) fold)))
              (unless (cond ((eq order :=) (eq x y))
                            ((eq order :<) (< x y))
                            ((eq order :>) (> x y))
                            ((eq order :<=) (<= x y))
                            (t (>= x y)))
                (return-from %char-relation nil))
              (setf x y))
            (setf more (cdr more)))
          t))))

(defun %char/= (c &rest more) (%char-relation :/= nil c more))
(defun %char< (c &rest more) (%char-relation :< nil c more))
(defun %char> (c &rest more) (%char-relation :> nil c more))
(defun %char<= (c &rest more) (%char-relation :<= nil c more))
(defun %char>= (c &rest more) (%char-relation :>= nil c more))
(defun %char-equal (c &rest more) (%char-relation := t c more))
(defun %char-not-equal (c &rest more) (%char-relation :/= t c more))
(defun %char-lessp (c &rest more) (%char-relation :< t c more))
(defun %char-greaterp (c &rest more) (%char-relation :> t c more))
(defun %char-not-greaterp (c &rest more) (%char-relation :<= t c more))
(defun %char-not-lessp (c &rest more) (%char-relation :>= t c more))

;;; String comparisons return the mismatch index in the first string.
;;; Compare the bounded substrings and return the index and the ordering
;;; of the first difference, :< :> or := when they are identical.
(defun %string-order (left right start1 end1 start2 end2 fold)
  (let* ((a (string left)) (b (string right))
         (stop1 (or end1 (length a))) (stop2 (or end2 (length b))))
    (%size (- (length a) (%size stop1)))
    (%size (- (length b) (%size stop2)))
    (%size (- stop1 (%size start1)))
    (%size (- stop2 (%size start2)))
    (loop while (< start1 stop1) do
      (when (eq start2 stop2) (return-from %string-order (values start1 :>)))
      (let ((x (%char-key (char a start1) fold)) (y (%char-key (char b start2) fold)))
        (unless (eq x y)
          (return-from %string-order (values start1 (if (< x y) :< :>)))))
      (setf start1 (+ start1 1) start2 (+ start2 1)))
    (values start1 (if (eq start2 stop2) := :<))))

(defun %string-compare (accept left right start1 end1 start2 end2 fold)
  (multiple-value-bind (index order) (%string-order left right start1 end1 start2 end2 fold)
    (if (%member order accept) index nil)))

(defun %string/= (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:< :>) a b start1 end1 start2 end2 nil))
(defun %string<= (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:< :=) a b start1 end1 start2 end2 nil))
(defun %string> (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:>) a b start1 end1 start2 end2 nil))
(defun %string>= (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:> :=) a b start1 end1 start2 end2 nil))
(defun %string-not-equal (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:< :>) a b start1 end1 start2 end2 t))
(defun %string-lessp (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:<) a b start1 end1 start2 end2 t))
(defun %string-greaterp (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:>) a b start1 end1 start2 end2 t))
(defun %string-not-greaterp (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:< :=) a b start1 end1 start2 end2 t))
(defun %string-not-lessp (a b &key (start1 0) end1 (start2 0) end2)
  (%string-compare '(:> :=) a b start1 end1 start2 end2 t))

;;; Case conversion in place. A word is a run of alphanumeric characters.
(defun %recase (text start end mode)
  (let* ((n (length text)) (stop (or end n)) (in-word nil))
    (%size (- n (%size stop)))
    (%size (- stop (%size start)))
    (loop while (< start stop) do
      (let ((c (char text start)))
        (setf (char text start)
              (cond ((eq mode :upcase) (%char-upcase c))
                    ((eq mode :downcase) (%char-downcase c))
                    (in-word (%char-downcase c))
                    (t (%char-upcase c))))
        (setf in-word (%alphanumericp c)))
      (setf start (+ start 1)))
    text))

(defun %string-capitalize (designator &key (start 0) end)
  (let ((text (string designator)))
    (%recase (replace (make-string (length text)) text) start end :capitalize)))
(defun %nstring-upcase (text &key (start 0) end) (%recase text start end :upcase))
(defun %nstring-downcase (text &key (start 0) end) (%recase text start end :downcase))
(defun %nstring-capitalize (text &key (start 0) end) (%recase text start end :capitalize))
