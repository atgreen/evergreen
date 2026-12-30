;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defvar *properties*)
(defvar *uppercase*)
(defvar *lowercase*)
(defvar *foldcase*)

(with-open-file (in "build/egs-unicode.sexp")
  (setf *properties* (read in) *uppercase* (read in)
        *lowercase* (read in) *foldcase* (read in)))

(defun character-entry (table ch &optional ranges)
  (let ((code (char-code ch)) (low 0) (high (ash (length table) -1)))
    (loop while (< low high) for mid = (ash (+ low high) -1)
          do (if (<= (svref table (* 2 mid)) code)
                 (setf low (1+ mid)) (setf high mid)))
    (when (plusp low)
      (let ((i (* 2 (1- low))))
        (when (or ranges (= (svref table i) code)) (svref table (1+ i)))))))

(defun character-flags (ch)
  (character-entry *properties* ch t))

(defun decimal-value (ch)
  (let ((digit (ash (character-flags ch) -4)))
    (when (plusp digit) (1- digit))))

(defun simple-case (table ch)
  (let ((text (character-entry table ch)))
    (cond ((null text) ch)
          ((= 1 (length text)) (char text 0))
          ((eq table *lowercase*) (char text 0))
          ((eq table *foldcase*) (char-downcase ch))
          (t ch))))

(defun compare-sequence (convert relation)
  ;; Order predicates compare each neighboring pair, including the last.
  (lambda (a b &rest others)
    (loop with previous = (funcall convert a)
          for item in (cons b others) for current = (funcall convert item)
          unless (funcall relation previous current) return +false+
          do (setf previous current)
          finally (return +true+))))

(defun bind-comparisons (bind prefix convert relations)
  (loop for suffix in '("=?" "<?" ">?" "<=?" ">=?") for relation in relations do
    (funcall bind (concatenate 'string prefix suffix) (compare-sequence convert relation))))

(defun character-procedures (bind)
  (flet ((flag (bit)
           (lambda (ch) (boolean-value (logbitp bit (character-flags ch)))))
         (fold (ch) (simple-case *foldcase* ch)))
    (funcall bind "char?" (lambda (x) (boolean-value (characterp x))))
    (funcall bind "char-alphabetic?" (flag 0))
    (funcall bind "char-upper-case?" (flag 1))
    (funcall bind "char-lower-case?" (flag 2))
    (funcall bind "char-whitespace?" (flag 3))
    (funcall bind "char-numeric?" (lambda (ch) (boolean-value (decimal-value ch))))
    (funcall bind "digit-value" (lambda (ch) (or (decimal-value ch) +false+)))
    (funcall bind "char->integer" #'char-code)
    (funcall bind "integer->char" #'scalar-character)
    (funcall bind "char-upcase" (lambda (ch) (simple-case *uppercase* ch)))
    (funcall bind "char-downcase" (lambda (ch) (simple-case *lowercase* ch)))
    (funcall bind "char-foldcase" #'fold)
    (let ((relations (list #'char= #'char< #'char> #'char<= #'char>=)))
      (bind-comparisons bind "char" #'identity relations)
      (bind-comparisons bind "char-ci" #'fold relations))))
