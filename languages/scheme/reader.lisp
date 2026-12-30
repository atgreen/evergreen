;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defpackage :evergreen.scheme.names (:use))
(defpackage :evergreen.scheme (:use :cl :evergreen.core))
(in-package :evergreen.scheme)

;; Distinct from the empty list and from any identifier in the program.
(defparameter +false+ :false)
(defparameter +true+ :true)

(defstruct source stream name (line 1) (column 1) prompt (prompted 0))
(defvar *reading-datum* nil)

(defun prompt-line (input)
  (when (and (source-prompt input) (/= (source-prompted input) (source-line input)))
    (setf (source-prompted input) (source-line input))
    (funcall (source-prompt input) *reading-datum*)))
(defstruct syntax value location)

(defun identifier (name)
  (intern name :evergreen.scheme.names))

(defun source-location (input)
  (format nil "~A:~D:~D" (source-name input) (source-line input) (source-column input)))

(defun ahead (input)
  (prompt-line input)
  (peek-char nil (source-stream input) nil nil))

(defun take (input)
  (prompt-line input)
  (let ((ch (read-char (source-stream input) nil nil)))
    (cond ((eql ch #\Newline)
           (incf (source-line input))
           (setf (source-column input) 1))
          (ch (incf (source-column input))))
    ch))

(defun space-p (ch)
  (member ch '(#\Space #\Tab #\Return #\Newline)))

(defun skip-space (input)
  (loop for ch = (ahead input) do
    (cond ((space-p ch) (take input))
          ((eql ch #\;)
           (loop for c = (take input) until (or (null c) (eql c #\Newline))))
          (t (return ch)))))

(defun delimited-text (input end location)
  (with-output-to-string (out)
    (loop for ch = (take input) do
      (cond ((null ch) (error "~A: missing closing ~C" location end))
            ((char= ch end) (return))
            ((char= ch #\\)
             (let ((escape (take input)))
               (write-char (case escape
                             (#\n #\Newline) (#\t #\Tab) (#\r #\Return)
                             ((#\" #\| #\\) escape)
                             (otherwise (error "~A: invalid escape" location)))
                           out)))
            (t (write-char ch out))))))

(defun token-text (input first)
  (with-output-to-string (out)
    (write-char first out)
    (loop for ch = (ahead input)
          until (or (null ch) (space-p ch) (find ch "();\"|'"))
          do (write-char (take input) out))))

(defun token-value (text location)
  (let ((start (if (find (char text 0) "+-") 1 0)))
    (cond ((and (= (length text) 3) (char= (char text 0) #\#)
                (char= (char text 1) #\\))
           (char text 2))
          ((member text '("#f" "#false") :test #'string-equal) +false+)
          ((member text '("#t" "#true") :test #'string-equal) +true+)
          ((char= (char text 0) #\#) (error "~A: unknown literal ~A" location text))
          ((and (< start (length text))
                (loop for i from start below (length text) always (digit-char-p (char text i))))
           (parse-integer text))
          ((equal text ".") :dot)
          (t (identifier text)))))

(defun read-form (input)
  ;; NIL marks EOF. Even an empty list has a syntax node. Keep the
  ;; dotted tail as a node so the binder can locate a rest parameter.
  (labels ((required (location)
             (or (form nil) (error "~A: expected a datum" location)))
           (items (location &optional vector)
             (let ((result nil))
               (loop for ch = (skip-space input) do
                 (unless ch (error "~A: missing closing parenthesis" location))
                 (when (char= ch #\)) (take input) (return (nreverse result)))
                 (let ((item (form t)))
                   (when (eq (syntax-value item) :dot)
                     (when (or vector (null result)) (error "~A: unexpected dot" (syntax-location item)))
                     (let ((tail (required (syntax-location item))))
                       (unless (eql (skip-space input) #\))
                         (error "~A: expected closing parenthesis" (source-location input)))
                       (take input)
                       (return (nreconc result tail))))
                   (push item result)))))
           (form (allow-dot)
             (when (skip-space input)
               (let* ((*reading-datum* t)
                      (location (source-location input))
                      (ch (take input))
                      (value
                        (case ch
                          (#\( (items location))
                          (#\) (error "~A: unexpected closing parenthesis" location))
                          (#\" (delimited-text input ch location))
                          (#\#
                           (if (eql (ahead input) #\()
                               (progn (take input) (coerce (items location t) 'simple-vector))
                               (token-value (token-text input ch) location)))
                          (#\| (identifier (delimited-text input ch location)))
                          (#\' (list (make-syntax :value (identifier "quote") :location location)
                                     (required location)))
                          (otherwise (token-value (token-text input ch) location)))))
                 (when (and (eq value :dot) (not allow-dot))
                   (error "~A: unexpected dot" location))
                 (make-syntax :value value :location location)))))
    (form nil)))
