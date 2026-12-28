;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Slynk's functions for a Lisp that is its own backend.

;;; ICL usually runs your code in another process, through Slynk. In a web
;;; browser both are the same image. These packages have the part of
;;; slynk-client's and Slynk's interface that ICL uses.

(defpackage #:slynk-client
  (:use #:cl)
  (:export #:slime-eval #:slime-eval-async #:slime-eval-async-in-thread #:slime-eval-in-thread
           #:slime-connect #:slime-close #:slime-network-error #:swank-connection
           #:*write-string-hook* #:*read-string-hook* #:*debug-hook* #:*debug-return-hook*
           #:*input-stream*))
(defpackage #:slynk
  (:use #:cl)
  (:export #:backtrace #:simple-completions #:operator-arglist #:describe-symbol #:set-package
           #:list-all-package-names #:slynk-macroexpand-1 #:slynk-macroexpand-all
           #:slynk-toggle-trace #:list-threads #:find-definitions-for-emacs
           ;; Only the debugger window, which is off in a browser, uses these.
           #:frame-locals-and-catch-tags #:eval-string-in-frame #:inspect-frame-var
           #:throw-to-toplevel #:invoke-nth-restart-for-emacs
           #:init-inspector #:inspector-pop #:inspect-nth-part))
;;; ICL sends a few forms that name SBCL's packages. EGCL has the same functions.
(defpackage #:sb-mop (:use))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (icl-web:re-export '#:egcl-mop '#:sb-mop))
(defpackage #:sb-impl (:use #:cl))
(defun sb-impl::%fun-name (function)
  (or (nth-value 2 (function-lambda-expression function))
      (and (typep function 'generic-function) (sb-mop:generic-function-name function))))

(defpackage #:slynk-backend
  (:use #:cl)
  (:export #:arglist #:who-references #:list-callers #:list-callees))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Evaluation
;;; ─────────────────────────────────────────────────────────────────────────────

(in-package #:slynk-client)

(defclass swank-connection () ())
(define-condition slime-network-error (error) ())
(define-condition not-handled (error)
  ((condition :initarg :condition))
  (:report (lambda (error stream)
             (let ((condition (slot-value error 'condition)))
               (princ condition stream)))))
(defvar +abort+ '+abort+)
(defvar *write-string-hook* nil)
(defvar *read-string-hook* nil)
(defvar *debug-hook* nil)
(defvar *debug-return-hook* nil)
(defvar *input-stream* nil "Standard input for the user's code, or NIL.")

;;; What the user sets in these stays set, and does not change how ICL works.
(defparameter *kept-variables*
  '(*package* *readtable* *read-base* *read-default-float-format* *read-eval* *read-suppress*
    *print-array* *print-base* *print-case* *print-circle* *print-escape* *print-gensym*
    *print-length* *print-level* *print-lines* *print-miser-width* *print-pretty*
    *print-radix* *print-readably* *print-right-margin* *gensym-counter* *random-state*))
(defvar *kept-values* nil)

(defun kept-values ()
  (or *kept-values*
      (setf *kept-values*
            (loop for name in *kept-variables*
                  collect (if (eq name '*package*)
                              (find-package '#:common-lisp-user)
                              (symbol-value name))))))

(defun slime-eval (form connection)
  "Evaluate FORM as the user's code. Signal an ERROR for whatever it did not handle."
  (declare (ignore connection))
  (flet ((fail (condition &optional hook)
           (declare (ignore hook))
           (return-from slime-eval
             (error 'not-handled :condition condition))))
    (handler-bind ((storage-condition #'fail))
      (progv *kept-variables* (kept-values)
        (let ((*standard-input* (or *input-stream* *standard-input*))
              (*debugger-hook* #'fail)
              ;; BREAK, and so an interrupt, skips *DEBUGGER-HOOK*.
              (egcl-ext:*invoke-debugger-hook* #'fail))
          (unwind-protect (simple-eval form)
            (setf *kept-values* (mapcar #'symbol-value *kept-variables*))))))))

(defun simple-eval (form)
  "EVAL, but without the compiler for a call on constants, which ICL makes at
   each key: (CL:FUNCALL (CL:READ-FROM-STRING name) argument...)."
  (flet ((constant (form)
           (cond ((and (consp form) (eq (first form) 'quote)) (second form))
                 ((or (consp form) (and (symbolp form) (not (constantp form))))
                  (return-from simple-eval (eval form)))
                 ((symbolp form) (symbol-value form))
                 (t form))))
    (if (and (consp form) (eq (first form) 'funcall)
             (consp (second form)) (eq (first (second form)) 'read-from-string)
             (stringp (second (second form))))
        (apply (read-from-string (second (second form))) (mapcar #'constant (cddr form)))
        (eval form))))

(defun slime-eval-in-thread (form connection &rest options)
  (declare (ignore options))
  (slime-eval form connection))
(defun slime-eval-async (form connection &optional continuation &rest options)
  (declare (ignore options))
  (let ((value (slime-eval form connection)))
    (when continuation (funcall continuation value))))
(defun slime-eval-async-in-thread (form connection &rest options)
  (declare (ignore options))
  (slime-eval form connection))
(defun slime-connect (host port &rest options)
  (declare (ignore host port options))
  (make-instance 'swank-connection))
(defun slime-close (connection) (declare (ignore connection)))
(defun slime-send (message connection) (declare (ignore message connection)))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Names
;;; ─────────────────────────────────────────────────────────────────────────────

(in-package #:slynk)

(defun package-named (name)
  (or (find-package name) (find-package (string-upcase name))))

(defun parse-name (string &optional package)
  "The symbol that STRING names, and whether there is one. Interns nothing."
  (let* ((*package* (or (and package (package-named package)) *package*))
         (colon (position #\: string))
         (home (cond ((null colon) *package*)
                     ((zerop colon) (find-package '#:keyword))
                     (t (package-named (subseq string 0 colon)))))
         (name (if colon (string-left-trim ":" (subseq string colon)) string)))
    (if home
        (multiple-value-bind (symbol status) (find-symbol (string-upcase name) home)
          (if status (values symbol status) (find-symbol name home)))
        (values nil nil))))

(defun common-prefix (strings)
  (if strings
      (reduce (lambda (a b) (subseq a 0 (or (mismatch a b) (length a)))) strings)
      ""))

(defun simple-completions (string package)
  "(COMPLETIONS COMMON-PREFIX), as Slynk returns them."
  (let* ((colon (position #\: string))
         (last-colon (position #\: string :from-end t))
         (home (cond ((null colon) (or (package-named package) *package*))
                     ((zerop colon) (find-package '#:keyword))
                     (t (package-named (subseq string 0 colon)))))
         (start (if last-colon (subseq string 0 (1+ last-colon)) ""))
         (prefix (if last-colon (subseq string (1+ last-colon)) string))
         (length (length prefix))
         (case (if (some #'upper-case-p string) #'identity #'string-downcase))
         (found '()))
    (flet ((note (name)
             (when (and (>= (length name) length)
                        (string-equal prefix name :end2 length))
               (push (concatenate 'string start (funcall case name)) found))))
      (cond ((null home))
            ((and colon (plusp colon) (= colon last-colon))
             (do-external-symbols (symbol home) (note (symbol-name symbol))))
            ;; Show another package's own symbols, not what it inherits.
            ((and colon (plusp colon))
             (do-symbols (symbol home)
               (when (eq (symbol-package symbol) home) (note (symbol-name symbol)))))
            (t (do-symbols (symbol home) (note (symbol-name symbol)))))
      (unless colon
        (dolist (package (list-all-packages))
          (note (concatenate 'string (package-name package) ":")))))
    (setf found (sort (delete-duplicates found :test #'string=) #'string<))
    (list found (common-prefix found))))

(defun slynk-backend:arglist (name)
  (let ((function (cond ((functionp name) name)
                        ((and (symbolp name) (macro-function name)))
                        ((fboundp name) (fdefinition name)))))
    (if function
        (or (ignore-errors
             (multiple-value-bind (list known) (egcl-ext:function-lambda-list
                                                (if (functionp name) function name))
               (if (or list known) list '())))
            '())
        :not-available)))

(defun operator-arglist (name package)
  "The arguments as ICL prints them, after the name and without parentheses."
  (ignore-errors
   (multiple-value-bind (symbol status) (parse-name name package)
     (let ((arglist (if status (slynk-backend:arglist symbol) :not-available)))
       (unless (eq arglist :not-available)
         (let ((*print-case* :downcase) (*print-pretty* nil)
               (*package* (or (symbol-package symbol) *package*)))
           (format nil "~{~A~^ ~}" arglist)))))))

(defun describe-symbol (name)
  (multiple-value-bind (symbol status) (parse-name name)
    (unless status (error "Unknown symbol: ~A" name))
    (with-output-to-string (*standard-output*) (describe symbol))))

(defun list-all-package-names (&optional nicknames)
  (loop for package in (list-all-packages)
        collect (package-name package)
        when nicknames append (package-nicknames package)))

(defun set-package (name)
  (let ((package (or (package-named name) (error "Package ~A not found." name))))
    (setf *package* package)
    (list (package-name package) (package-name package))))

(defun definitions-of (name)
  (multiple-value-bind (symbol status) (parse-name name)
    (when status
      (loop for kind in '(function macro class structure generic-function variable)
            for source = (ignore-errors (egcl-ext:definition-source symbol kind))
            when source collect (cons kind source)))))

(defun find-definitions-for-emacs (name)
  (declare (ignorable name))
  '())

(defun slynk-backend:who-references (name) (declare (ignore name)) '())
(defun slynk-backend:list-callers (name) (declare (ignore name)) '())
(defun slynk-backend:list-callees (name) (declare (ignore name)) '())

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Tools
;;; ─────────────────────────────────────────────────────────────────────────────

(defun expansion (expander string)
  (let ((*print-case* :downcase) (*print-pretty* t) (*print-right-margin* 80)
        (*print-length* nil) (*print-level* nil))
    (string-left-trim '(#\Newline)
                      (prin1-to-string (values (funcall expander (read-from-string string)))))))
(defun slynk-macroexpand-1 (string) (expansion #'macroexpand-1 string))
(defun slynk-macroexpand-all (string) (expansion #'egcl-ext:macroexpand-all string))

(defun slynk-toggle-trace (string)
  (let ((name (read-from-string string)))
    (cond ((not (fboundp name)) (format nil "~S is not a function." name))
          ((member name (eval '(trace)) :test #'equal)
           (eval `(untrace ,name))
           (format nil "~S is now untraced." name))
          (t (eval `(trace ,name))
             (format nil "~S is now traced." name)))))

(defun list-threads ()
  '((:id :name :status) (1 "main" "Running")))

(defvar *backtrace* '() "The frames at the last error, as strings.")

(defun evaluator-frame-p (line)
  "Whether LINE is a frame of EGCL or of ICL, not of the user's code."
  (or (search "(:LAMBDA " line) (search "#:LAMBDA" line) (search "EGCL" line)
      (search "SLYNK" line) (search "ICL::" line)))

(defun note-backtrace ()
  "Keep the frames of the user's code. ICL asks for them after they are gone."
  (setf *backtrace*
        (or (ignore-errors
             (loop for frame in (egcl-ext:compute-backtrace 0 60)
                   for line = (with-output-to-string (stream)
                                (egcl-ext:print-frame frame stream))
                   until (search "SIMPLE-EVAL" line)
                   unless (evaluator-frame-p line) collect line))
            '())))

(defun backtrace (start end)
  "One line of text for each frame."
  (let ((frames (subseq *backtrace* (min start (length *backtrace*))
                        (min end (length *backtrace*)))))
    (when frames
      (format nil "~{~A~^~%~}"
              (loop for frame in frames for index from start
                    collect (format nil "~3D: ~A" index frame))))))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Inspector
;;; ─────────────────────────────────────────────────────────────────────────────

(defstruct (istate (:conc-name istate.)) object parts)
(defstruct (inspector (:conc-name inspector-%)) (history (make-array 8 :adjustable t :fill-pointer 0)))
(defvar *inspector* (make-inspector))
(defvar *most-parts* 500 "How many elements of a collection to list.")
(defun current-inspector () *inspector*)
(defun current-istate ()
  (let ((history (inspector-%history *inspector*)))
    (and (plusp (length history)) (aref history (1- (length history))))))

(defun short-string (object &optional (most 200))
  (let ((text (handler-case
                  (let ((*print-length* 20) (*print-level* 4) (*print-pretty* nil)
                        (*print-circle* t) (*print-readably* nil))
                    (prin1-to-string object))
                (error () (format nil "#<unprintable ~S>" (type-of object))))))
    ;; ICL ends an entry at a newline.
    (setf text (substitute #\Space #\Newline text))
    (if (> (length text) most) (concatenate 'string (subseq text 0 most) "...") text)))

(defun structure-slots-of (object)
  "EGCL lists no slots for a structure class. #S(NAME :SLOT value ...) has the
   names, and SLOT-VALUE says which are real."
  (let ((text (let ((*print-level* 1) (*print-length* nil) (*print-pretty* nil) (*print-case* :upcase)
                    (*print-escape* t) (*print-circle* nil) (*print-lines* nil))
                (prin1-to-string object)))
        (slots '()) (start 0))
    (loop
      (let* ((at (or (search " :" text :start2 start) (return (nreverse slots))))
             (end (or (position-if (lambda (char) (find char " )")) text :start (+ at 2))
                      (length text)))
             (name (string-trim "|" (subseq text (+ at 2) end))))
        (unless (assoc name slots :test #'string-equal)
          (dolist (symbol (find-all-symbols name))
            (multiple-value-bind (value failure) (ignore-errors (slot-value object symbol))
              (unless failure
                (push (list (string-downcase name) value) slots)
                (return)))))
        (setf start (+ at 2))))))

(defun slots-of (object)
  (when (typep object 'structure-object)
    (return-from slots-of (structure-slots-of object)))
  (loop for slot in (egcl-mop:class-slots (class-of object))
        for name = (egcl-mop:slot-definition-name slot)
        collect (if (slot-boundp object name)
                    (list (string-downcase name) (slot-value object name))
                    (list (string-downcase name) nil "unbound"))))

(defun parts-of (object)
  "A list of (LABEL OBJECT), or (LABEL NIL TEXT) for what cannot be inspected."
  (flet ((elements (count function)
           (append (loop for i below (min count *most-parts*)
                         collect (list (princ-to-string i) (funcall function i)))
                   (when (> count *most-parts*)
                     (list (list "..." nil (format nil "~D more" (- count *most-parts*))))))))
    (typecase object
      (cons
       (append (list (list "car" (car object)) (list "cdr" (cdr object)))
               (let ((length (ignore-errors (list-length object))))
                 (when length
                   (cons (list "length" length)
                         (let ((rest object)) (elements length (lambda (i) (declare (ignore i)) (pop rest)))))))))
      (symbol
       (remove nil
               (list (list "name" (symbol-name object))
                     (list "package" (symbol-package object))
                     (if (boundp object) (list "value" (symbol-value object)) (list "value" nil "unbound"))
                     (cond ((macro-function object) (list "macro" (macro-function object)))
                           ((fboundp object) (list "function" (fdefinition object))))
                     (when (find-class object nil) (list "class" (find-class object)))
                     (when (symbol-plist object) (list "plist" (symbol-plist object)))
                     (when (documentation object 'function)
                       (list "documentation" (documentation object 'function))))))
      (hash-table
       (list* (list "count" (hash-table-count object)) (list "test" (hash-table-test object))
              (loop for key being the hash-keys of object using (hash-value value)
                    repeat *most-parts* collect (list (short-string key 60) value))))
      (string (list* (list "length" (length object)) (elements (length object) (lambda (i) (char object i)))))
      (vector (list* (list "length" (length object)) (list "element type" (array-element-type object))
                     (elements (length object) (lambda (i) (aref object i)))))
      (array (list* (list "dimensions" (array-dimensions object))
                    (list "element type" (array-element-type object))
                    (elements (array-total-size object) (lambda (i) (row-major-aref object i)))))
      (package
       (list (list "name" (package-name object)) (list "nicknames" (package-nicknames object))
             (list "use list" (package-use-list object))
             (list "used by" (package-used-by-list object))
             (list "external symbols"
                   (let ((symbols '()))
                     (do-external-symbols (symbol object) (push symbol symbols))
                     (sort symbols #'string<)))))
      (generic-function
       (list (list "name" (egcl-mop:generic-function-name object))
             (list "lambda list" (egcl-mop:generic-function-lambda-list object))
             (list "methods" (egcl-mop:generic-function-methods object))))
      (function
       (list (list "name" (sb-impl::%fun-name object))
             (list "lambda list" (ignore-errors (values (egcl-ext:function-lambda-list object))))))
      (class
       (list (list "name" (class-name object))
             (list "direct superclasses" (egcl-mop:class-direct-superclasses object))
             (list "direct subclasses" (egcl-mop:class-direct-subclasses object))
             (list "direct slots" (egcl-mop:class-direct-slots object))
             (list "precedence list" (ignore-errors (egcl-mop:class-precedence-list object)))))
      (integer
       (list* (list "decimal" nil (format nil "~D" object)) (list "hexadecimal" nil (format nil "#x~X" object))
              (list "octal" nil (format nil "#o~O" object)) (list "binary" nil (format nil "#b~B" object))
              (list "bits" (integer-length object))
              (when (< -1 object char-code-limit)
                (let ((char (code-char object))) (when char (list (list "character" char)))))))
      (ratio (list (list "numerator" (numerator object)) (list "denominator" (denominator object))
                   (list "float" (ignore-errors (coerce object 'double-float)))))
      (complex (list (list "real part" (realpart object)) (list "imaginary part" (imagpart object))))
      (character (list (list "code" (char-code object)) (list "name" (char-name object))))
      (pathname (list (list "namestring" (namestring object)) (list "directory" (pathname-directory object))
                      (list "name" (pathname-name object)) (list "type" (pathname-type object))))
      (t (or (ignore-errors (slots-of object)) '())))))

(defun inspect-object (object &optional (push t))
  "What ICL shows of OBJECT, in the form Slynk gives it."
  (let* ((parts (cons (list "class" (class-of object))
                      (parts-of object)))
         (state (make-istate :object object :parts (coerce parts 'vector))))
    (when push (vector-push-extend state (inspector-%history *inspector*)))
    (list :title (short-string object 100)
          :id 0
          :content (list (loop for (label part text) in parts for index from 0
                               append (list label ": "
                                            (if text text (list :value (short-string part) index))
                                            (string #\Newline)))
                         (length parts) 0 (length parts)))))

(defun init-inspector (string)
  (setf *inspector* (make-inspector))
  (inspect-object (eval (read-from-string string))))
(defun inspect-nth-part (index)
  (inspect-object (second (aref (istate.parts (current-istate)) index))))
(defun inspector-pop ()
  (let ((history (inspector-%history *inspector*)))
    (when (> (length history) 1)
      (vector-pop history)
      (inspect-object (istate.object (current-istate)) nil))))
