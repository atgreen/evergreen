;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The pretty printer (CLHS 22.2). A pretty stream is an %OUTPUT whose
;;; target is a %PP: it records the outermost logical block as a tree of
;;; text, conditional newlines, indentation, tabs and nested blocks. When
;;; that block closes, %PP-LAYOUT decides the line breaks against
;;; *PRINT-RIGHT-MARGIN* and writes the result to the real destination.

(declaim (special *print-pretty* *print-right-margin* *print-miser-width* *print-lines*
                  *print-level* *print-length* *print-circle* *print-readably*
                  *standard-output* *terminal-io*
                  *%circle-counts* *%circle-labels* *%circle-next* *%pp-level*
                  *%pp-start-column*))

;;; FORMAT's ~< lays a block out from its buffer's column.
(defvar *%pp-start-column* nil)

(defstruct (%pp-block (:constructor %pp-block (prefix per-line suffix)) (:copier nil))
  prefix per-line suffix (items nil))

(defstruct (%pp (:constructor %pp-make (destination column)) (:copier nil))
  destination column (stack nil))

;;; The state of one logical block's list for PPRINT-POP.
(defstruct (%pp-state (:constructor %pp-state (rest)) (:copier nil))
  rest (count 0))

(defun %pretty-stream-p (stream)
  (and (%output-p stream) (%pp-p (%output-target stream))))

(defun %pp-of (stream)
  (let ((s (cond ((null stream) *standard-output*) ((eq stream t) *terminal-io*) (t stream))))
    (and (%pretty-stream-p s) (%output-target s))))

;;; Text written to a pretty stream.
(defun %pp-text (pp text)
  (let ((block (car (%pp-stack pp))))
    (if block
        (setf (%pp-block-items block) (cons text (%pp-block-items block)))
        (%send (%pp-destination pp) text))))

(defun %pp-token (pp token)
  (let ((block (car (%pp-stack pp))))
    (when block (setf (%pp-block-items block) (cons token (%pp-block-items block))))))

;;; The column a destination stream is at, or 0 when it is not known.
(defun %stream-column (stream)
  (or (%destination-column (cond ((null stream) *standard-output*) ((eq stream t) *terminal-io*) (t stream)))
      0))

;;; Open a logical block on STREAM: a nested block of a pretty stream, or
;;; a new pretty stream over a plain one.
(defun %pp-start (stream prefix per-line suffix)
  (let ((block (%pp-block prefix per-line suffix)))
    (if (%pretty-stream-p stream)
        (let ((pp (%output-target stream)))
          (%pp-token pp block)
          (push block (%pp-stack pp))
          stream)
        (let ((pp (%pp-make stream (if (and (boundp '*%pp-start-column*) *%pp-start-column*)
                                       *%pp-start-column*
                                       (%stream-column stream)))))
          (push block (%pp-stack pp))
          (%open pp)))))

(defun %pp-end (stream)
  (let* ((pp (%output-target stream)) (block (pop (%pp-stack pp))))
    ;; Items were recorded newest first.
    (setf (%pp-block-items block) (nreverse (%pp-block-items block)))
    (when (null (%pp-stack pp))
      (%send (%pp-destination pp) (%pp-layout block (%pp-column pp))))))

;;; Layout. Widths are measured flat; a mandatory newline is infinite.
(defconstant +pp-infinite+ 1000000000)

(defun %pp-text-width (text)
  (if (find #\Newline text) +pp-infinite+ (length text)))

(defun %pp-width (item)
  (cond ((stringp item) (%pp-text-width item))
        ((%pp-block-p item)
         (let ((w (+ (length (or (%pp-block-per-line item) (%pp-block-prefix item) ""))
                     (length (or (%pp-block-suffix item) "")))))
           (dolist (x (%pp-block-items item) (min w +pp-infinite+))
             (setf w (+ w (%pp-width x))))))
        ((and (consp item) (eq (car item) :newline))
         (if (eq (second item) :mandatory) +pp-infinite+ 0))
        (t 0)))

;;; The flat width from ITEMS until the next conditional newline of the
;;; same block. If the block ends first, the section goes on past SUFFIX
;;; into AFTER, the text that follows the block up to the next newline of
;;; an enclosing block (CLHS 22.2.1.1).
(defun %pp-section-width (items suffix after)
  (let ((w 0))
    (dolist (x items (min +pp-infinite+ (+ w (length (or suffix "")) after)))
      (when (and (consp x) (eq (car x) :newline)) (return w))
      (setf w (min +pp-infinite+ (+ w (%pp-width x)))))))

(defun %pp-layout (root column)
  (let ((out (make-array 64 :element-type 'character :adjustable t :fill-pointer 0))
        (col column) (lines 0)
        (margin (or *print-right-margin* 80))
        (miser *print-miser-width*)
        (limit (and (not *print-readably*) *print-lines*))
        (prefixes nil) (suffixes nil))
    (labels ((emit (text)
               (dotimes (i (length text)) (vector-push-extend (char text i) out))
               (let ((newline (position #\Newline text :from-end t)))
                 (setf col (if newline (- (length text) newline 1) (+ col (length text))))))
             (pad (to)
               (when (> to col) (emit (make-string (- to col) :initial-element #\Space))))
             (trim ()
               (loop while (and (plusp (fill-pointer out))
                                (eql (char out (1- (fill-pointer out))) #\Space))
                     do (setf (fill-pointer out) (1- (fill-pointer out)))))
             (newline (indent &optional literal)
               (setf lines (+ lines 1))
               (when (and limit (>= lines limit))
                 ;; *PRINT-LINES*: end the last line with " ..", then close
                 ;; every open block.
                 (trim)
                 (emit " ..")
                 (dolist (s suffixes) (emit s))
                 (throw '%pp-lines nil))
               ;; A line taken at a conditional newline loses its trailing blanks.
               (unless literal (trim))
               (emit (string #\Newline))
               (dolist (p (reverse prefixes))
                 (pad (car p))
                 (emit (cdr p)))
               (pad indent))
             (render (block after)
               (let ((broke nil) (section-broke nil)
                     (start col))
                 (emit (or (%pp-block-per-line block) (%pp-block-prefix block) ""))
                 (when (%pp-block-per-line block)
                   (push (cons start (%pp-block-per-line block)) prefixes))
                 (push (or (%pp-block-suffix block) "") suffixes)
                 (let* ((base col) (indent base)
                        (items (%pp-block-items block))
                        (suffix (%pp-block-suffix block))
                        (fits (<= (+ col (%pp-width-of items suffix) after) margin))
                        (miser-p (and miser (>= base (- margin miser)))))
                   (loop while items do
                     (let ((item (pop items)))
                       (cond ((stringp item)
                              ;; Literal newlines repeat per-line prefixes
                              ;; without adding conditional indentation.
                              (let ((start 0))
                                (loop for end = (position #\Newline item :start start)
                                      while end do
                                        (emit (subseq item start end))
                                        (newline 0 t)
                                        (setf start (1+ end) broke t section-broke t))
                                (emit (if (zerop start) item (subseq item start)))))
                             ((%pp-block-p item)
                              (when (render item (%pp-section-width items suffix after))
                                (setf broke t section-broke t)))
                             ((eq (car item) :indent)
                              (unless miser-p
                                (setf indent (max 0 (if (eq (second item) :block)
                                                        (+ base (third item))
                                                        (+ col (third item)))))))
                             ((eq (car item) :tab)
                              (destructuring-bind (kind colnum colinc) (cdr item)
                                (let* ((relative (member kind '(:line-relative :section-relative)))
                                       (origin (if (member kind '(:section :section-relative)) base 0))
                                       (here (- col origin)))
                                  (pad (+ origin
                                          (if relative
                                              (let ((target (+ here colnum)))
                                                (if (and colinc (> colinc 1))
                                                    (* colinc (ceiling target colinc))
                                                    target))
                                              (cond ((< here colnum) colnum)
                                                    ((and colinc (plusp colinc))
                                                     (+ here (- colinc (mod (- here colnum) colinc))))
                                                    (t here))))))))
                             (t
                              (let ((kind (second item)))
                                (when (case kind
                                        (:mandatory t)
                                        (:linear (not fits))
                                        (:miser (and miser-p (not fits)))
                                        (:fill (or (and miser-p (not fits)) section-broke
                                                   (> (+ col (%pp-section-width items suffix after))
                                                      margin))))
                                  (newline indent)
                                  (setf broke t)))
                              (setf section-broke nil)))))
                   (pop suffixes)
                   (emit (or (%pp-block-suffix block) ""))
                   (when (%pp-block-per-line block) (pop prefixes))
                   broke))))
      (catch '%pp-lines (render root 0))
      (coerce out 'simple-string))))

(defun %pp-width-of (items suffix)
  (let ((w (length (or suffix ""))))
    (dolist (x items (min w +pp-infinite+))
      (setf w (+ w (%pp-width x))))))

;;; The layout operations. Outside a pretty stream, or with *PRINT-PRETTY*
;;; false, they do nothing (CLHS PPRINT-NEWLINE, #788).
(defun %pprint-newline (kind &optional stream)
  (unless (member kind '(:linear :fill :miser :mandatory))
    (error 'type-error :datum kind :expected-type '(member :linear :fill :miser :mandatory)))
  (let ((pp (%pp-of stream)))
    (when (and pp *print-pretty*) (%pp-token pp (list :newline kind))))
  nil)

(defun %pprint-indent (relative-to n &optional stream)
  (unless (member relative-to '(:block :current))
    (error 'type-error :datum relative-to :expected-type '(member :block :current)))
  (unless (realp n) (error 'type-error :datum n :expected-type 'real))
  (let ((pp (%pp-of stream)))
    (when (and pp *print-pretty*) (%pp-token pp (list :indent relative-to (round n)))))
  nil)

(defun %pprint-tab (kind colnum colinc &optional stream)
  (unless (member kind '(:line :section :line-relative :section-relative))
    (error 'type-error :datum kind
                       :expected-type '(member :line :section :line-relative :section-relative)))
  (let ((pp (%pp-of stream)))
    (when (and pp *print-pretty*) (%pp-token pp (list :tab kind colnum colinc))))
  nil)

;;; PPRINT-LOGICAL-BLOCK's run-time part. FUNCTION takes the pretty stream
;;; and the list state, and runs the body.
(defun %pp-logical-block (stream object prefix per-line suffix function)
  (let ((dest (cond ((null stream) *standard-output*) ((eq stream t) *terminal-io*) (t stream))))
    (when (and prefix per-line)
      (error "PPRINT-LOGICAL-BLOCK takes :PREFIX or :PER-LINE-PREFIX, not both"))
    (dolist (s (list prefix per-line suffix))
      (unless (or (null s) (stringp s)) (error 'type-error :datum s :expected-type 'string)))
    (cond ((not (listp object)) (write object :stream dest))
          ((and *print-level* (not *print-readably*) (>= (%pp-level) *print-level*))
           (%send dest "#"))
          ((and *print-circle* (null (%circle-counts)))
           ;; The outermost block counts references for every nested print.
           (let ((*%circle-counts* (%reference-counts object))
                 (*%circle-labels* (make-hash-table :test 'eq))
                 (*%circle-next* (list 0)))
             (%pp-labelled-block dest object prefix per-line suffix function)))
          (t (%pp-labelled-block dest object prefix per-line suffix function)))
    nil))

;;; Under *PRINT-CIRCLE*: write #n# for an object already labelled and
;;; return true, or write #n= before the first print of a shared one.
(defun %pp-circle-label (dest object)
  (let ((label (and (%circle-labels) object (gethash object (%circle-labels)))))
    (cond (label (%send dest (format nil "#~D#" label)) t)
          (t (when (and (%circle-counts) object (> (gethash object (%circle-counts) 0) 1))
               (let ((n (+ (car (%circle-next)) 1)))
                 (setf (car (%circle-next)) n (gethash object (%circle-labels)) n)
                 (%send dest (format nil "#~D=" n))))
             nil))))

(defun %pp-labelled-block (dest object prefix per-line suffix function)
  (unless (%pp-circle-label dest object)
    (let ((stream (%pp-start dest prefix per-line suffix))
          (*%pp-level* (+ (%pp-level) 1)))
      (unwind-protect (funcall function stream (%pp-state object))
        (%pp-end stream)))))

;;; PPRINT-POP: the next element, or a second value T when the block must
;;; end: the list ran out as a dotted tail, *PRINT-LENGTH* was reached, or
;;; the rest is shared under *PRINT-CIRCLE* (CLHS PPRINT-POP).
(defun %pp-pop (state stream)
  (let ((rest (%pp-state-rest state)) (count (%pp-state-count state)))
    (cond ((not (listp rest))
           (%send stream ". ")
           (write rest :stream stream)
           (values nil t))
          ((and *print-length* (not *print-readably*) (>= count *print-length*))
           (%send stream "...")
           (values nil t))
          ((and rest (plusp count) (%circle-counts)
                (or (gethash rest (%circle-labels)) (> (gethash rest (%circle-counts) 0) 1)))
           (%send stream ". ")
           (write rest :stream stream)
           (values nil t))
          (t (setf (%pp-state-count state) (+ count 1)
                   (%pp-state-rest state) (cdr rest))
             (values (car rest) nil)))))

(defun %pp-exhausted-p (state) (null (%pp-state-rest state)))

;;; PPRINT-FILL, PPRINT-LINEAR and PPRINT-TABULAR as logical blocks.
(defun %pprint-elements (stream list colon-p kind &optional tabsize)
  (%pp-logical-block stream list (if colon-p "(" "") nil (if colon-p ")" "")
                     (lambda (s state)
                       (block elements
                         (unless (%pp-exhausted-p state)
                           (loop
                             (multiple-value-bind (x done) (%pp-pop state s)
                               (when done (return-from elements))
                               (write x :stream s))
                             (when (%pp-exhausted-p state) (return-from elements))
                             (%send s " ")
                             (when tabsize (%pprint-tab :section-relative 0 tabsize s))
                             (%pprint-newline kind s))))))
  nil)

(defun %pprint-fill (stream list &optional (colon-p t) at-sign-p)
  (declare (ignore at-sign-p))
  (%pprint-elements stream list colon-p :fill))

(defun %pprint-linear (stream list &optional (colon-p t) at-sign-p)
  (declare (ignore at-sign-p))
  (%pprint-elements stream list colon-p :linear))

(defun %pprint-tabular (stream list &optional (colon-p t) at-sign-p (tabsize 16))
  (declare (ignore at-sign-p))
  (%pprint-elements stream list colon-p :fill (or tabsize 16)))

;;; The standard pprint dispatch for conses (CLHS 22.2.1.4, 22.4).
;;; Special forms and standard macros have their own layouts; a call of an
;;; FBOUNDP symbol has the function-call layout; any other list is filled.
;;; User entries made with SET-PPRINT-DISPATCH come first.

(defun %pp-dispatch-function (object)
  (multiple-value-bind (function found) (%pprint-dispatch object)
    (and found function)))

(defun %pp-standard-cons (stream list)
  (let ((head (car list)))
    (funcall (or (and (symbolp head) (%pp-form-layout head))
                 (if (and (symbolp head) head (fboundp head)) #'%pp-fun-call #'%pprint-fill))
             stream list)))

(defun %pp-format (stream control list)
  (format stream control list))

(defun %pp-fun-call (stream list)
  (%pp-format stream "~:<~^~W~^ ~:_~:I~@{~W~^ ~:_~}~:>" list))

(defun %pp-spread-fun-call (stream list)
  (%pp-format stream "~:<~^~W~^ ~:_~:I~@{~W~^ ~:@_~}~:>" list))

(defun %pp-block-form (stream list)
  (%pp-format stream "~:<~^~W~^~3I ~:_~W~1I~@{ ~_~W~}~:>" list))

(defun %pp-let (stream list)
  (%pp-format stream "~:<~^~W~^ ~@_~:<~@{~:<~^~W~@{ ~_~W~}~:>~^ ~_~}~:>~1I~^~:@_~@{~W~^ ~_~}~:>"
              list))

(defun %pp-progn (stream list) (%pprint-linear stream list))

(defun %pp-progv (stream list)
  (%pp-format stream "~:<~^~W~^~3I ~_~W~^ ~_~W~^~1I~@{ ~_~W~}~:>" list))

(defun %pp-prog2 (stream list)
  (%pp-format stream "~:<~^~W~^~3I ~:_~W~^ ~_~W~^~1I~@{ ~_~W~}~:>" list))

(defun %pp-if (stream list)
  (%pp-format stream "~:<~^~W~^ ~:I~W~^ ~:@_~@{~W~^ ~:@_~}~:>" list))

(defun %pp-case (stream list)
  (%pp-format stream "~:<~^~W~^ ~3I~:_~W~1I~@{ ~_~:<~^~:/pprint-fill/~^~@{ ~_~W~}~:>~}~:>" list))

(defun %pp-typecase (stream list)
  (%pp-format stream "~:<~^~W~^ ~3I~:_~W~1I~@{ ~_~:<~^~W~^~@{ ~_~W~}~:>~}~:>" list))

(defun %pp-defpackage (stream list)
  (%pp-format stream "~:<~W~^ ~3I~:_~W~^~1I~@{~:@_~:<~^~W~^ ~:I~@_~@{~W~^ ~_~}~:>~}~:>" list))

;;; 'X and #'X for (QUOTE X) and (FUNCTION X).
(defun %pp-quote (stream list)
  (if (and (consp (cdr list)) (null (cddr list)))
      (unless (%pp-circle-label stream list)
        (write-string (if (eq (car list) 'function) "#'" "'") stream)
        (write (cadr list) :stream stream))
      (%pprint-fill stream list)))

;;; A vector filled like a list, after #( (CLHS 22.2.1.4). Labels for
;;; shared vectors stay with the ordinary printer.
(defun %pp-vector (stream vector)
  (cond ((and *print-level* (not *print-readably*) (>= (%pp-level) *print-level*))
         (write-string "#" stream))
        (t
         (%pp-labelled-block stream nil "#(" nil ")"
           (lambda (s state)
             (declare (ignore state))
             (dotimes (i (length vector))
               (when (plusp i) (write-char #\Space s) (%pprint-newline :fill s))
               (when (and *print-length* (not *print-readably*) (>= i *print-length*))
                 (write-string "..." s)
                 (return))
               (write (aref vector i) :stream s)))))))

(defun %pp-elements (stream state kind)
  ;; The rest of a block's list, each element after a blank and a KIND newline.
  (loop
    (when (%pp-exhausted-p state) (return))
    (write-char #\Space stream)
    (%pprint-newline kind stream)
    (multiple-value-bind (x done) (%pp-pop state stream)
      (when done (return))
      (write x :stream stream))))

;;; A lambda list: a break before each lambda-list keyword, fill otherwise.
(defun %pp-lambda-list (stream list)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (let ((kind :required) (first t))
        (loop
          (when (%pp-exhausted-p state) (return))
          (unless first (write-char #\Space s))
          (multiple-value-bind (arg done) (%pp-pop state s)
            (when done (return))
            (case arg
              ((&optional &aux) (setf kind :optional) (%pprint-newline :linear s))
              ((&rest &body) (setf kind :required) (%pprint-newline :linear s))
              (&key (setf kind :key) (%pprint-newline :linear s))
              (t (%pprint-newline :fill s)))
            ;; A destructuring sublist is a linear block of its elements.
            (if (and (eq kind :required) (consp arg))
                (%pprint-linear s arg)
                (if (consp arg)
                    (%pp-logical-block s arg "(" nil ")"
                      (lambda (s2 st2)
                        (unless (%pp-exhausted-p st2)
                          (multiple-value-bind (x d) (%pp-pop st2 s2)
                            (unless d
                              (if (and (eq kind :key) (consp x))
                                  (%pprint-fill s2 x)
                                  (write x :stream s2))
                              (%pp-elements s2 st2 :linear))))))
                    (write arg :stream s))))
          (setf first nil))))))

;;; NAME, a miser break, then the lambda list and the body:
;;; (DEFUN NAME (ARGS) BODY...) and also DEFMACRO, DEFTYPE and the like.
(defun %pp-defun (stream list &optional method-p)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (block form
        (flet ((next () (multiple-value-bind (x done) (%pp-pop state s)
                          (when done (return-from form))
                          x))
               (more () (when (%pp-exhausted-p state) (return-from form))))
          (more) (write (next) :stream s)
          (more) (write-char #\Space s) (%pprint-newline :miser s) (%pprint-indent :current 0 s)
          (write (next) :stream s)
          ;; Consume method qualifiers through PPRINT-POP. Looking ahead
          ;; with a sequence operation assumes a proper, finite form.
          (when method-p
            (loop for tail = (%pp-state-rest state)
                  while (and (consp tail) (not (listp (car tail))))
                  do (write-char #\Space s) (write (next) :stream s)))
          (more) (write-char #\Space s) (%pprint-newline :fill s)
          (%pp-lambda-list s (next))
          (%pprint-indent :block 1 s)
          (%pp-elements s state :linear))))))

(defun %pp-defmethod (stream list)
  (%pp-defun stream list t))

;;; (LAMBDA ARGS BODY...) and (DESTRUCTURING-BIND ARGS FORM BODY...).
(defun %pp-lambda (stream list &optional (forms 0))
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (block form
        (flet ((next () (multiple-value-bind (x done) (%pp-pop state s)
                          (when done (return-from form))
                          x))
               (more () (when (%pp-exhausted-p state) (return-from form))))
          (more) (write (next) :stream s)
          (more) (%pprint-indent :block 3 s) (write-char #\Space s)
          (%pprint-newline (if (plusp forms) :linear :fill) s)
          (%pp-lambda-list s (next))
          (dotimes (i forms)
            (more) (write-char #\Space s) (%pprint-newline :linear s) (write (next) :stream s))
          (%pprint-indent :block 1 s)
          (%pp-elements s state :linear))))))

(defun %pp-destructuring-bind (stream list) (%pp-lambda stream list 1))

;;; (FLET ((NAME ARGS BODY...) ...) BODY...), also LABELS and MACROLET.
(defun %pp-flet (stream list)
  (if (and (consp (cdr list)) (consp (cddr list)) (listp (cadr list)))
      (%pp-logical-block stream list "(" nil ")"
        (lambda (s state)
          (block form
            (multiple-value-bind (x done) (%pp-pop state s)
              (when done (return-from form))
              (write x :stream s))
            (when (%pp-exhausted-p state) (return-from form))
            (write-char #\Space s) (%pprint-newline :miser s)
            (multiple-value-bind (defs done) (%pp-pop state s)
              (when done (return-from form))
              (%pp-logical-block s defs "(" nil ")"
                (lambda (s2 st2)
                  (loop
                    (when (%pp-exhausted-p st2) (return))
                    (multiple-value-bind (def d) (%pp-pop st2 s2)
                      (when d (return))
                      (if (and (consp def) (consp (cdr def)))
                          (%pp-logical-block s2 def "(" nil ")"
                            (lambda (s3 st3)
                              (block def
                                (multiple-value-bind (name d3) (%pp-pop st3 s3)
                                  (when d3 (return-from def))
                                  (write name :stream s3))
                                (when (%pp-exhausted-p st3) (return-from def))
                                (%pprint-indent :block 3 s3) (write-char #\Space s3)
                                (%pprint-newline :fill s3)
                                (multiple-value-bind (args d3) (%pp-pop st3 s3)
                                  (when d3 (return-from def))
                                  (%pp-lambda-list s3 args))
                                (%pprint-indent :block 1 s3)
                                (unless (%pp-exhausted-p st3)
                                  (%pprint-newline :mandatory s3)
                                  (multiple-value-bind (x d3) (%pp-pop st3 s3)
                                    (when d3 (return-from def))
                                    (write x :stream s3))
                                  (%pp-elements s3 st3 :linear)))))
                          (write def :stream s2)))
                    (when (%pp-exhausted-p st2) (return))
                    (write-char #\Space s2) (%pprint-newline :linear s2)))))
            (%pprint-indent :block 1 s)
            (unless (%pp-exhausted-p state)
              (%pprint-newline :mandatory s)
              (multiple-value-bind (x done) (%pp-pop state s)
                (when done (return-from form))
                (write x :stream s))
              (%pp-elements s state :linear)))))
      (%pprint-fill stream list)))

;;; (SETQ VAR FORM ...): pairs, one per line when they do not fit.
(defun %pp-setq (stream list)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (block form
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (write x :stream s))
        (when (%pp-exhausted-p state) (return-from form))
        (write-char #\Space s)
        (unless (listp (cdr list)) (write-string ". " s))
        (%pprint-newline :miser s)
        (%pp-logical-block s (cdr list) "" nil ""
          (lambda (s2 st2)
            (loop
              (%pprint-indent :block 2 s2)
              (multiple-value-bind (x d) (%pp-pop st2 s2)
                (when d (return))
                (write x :stream s2))
              (when (%pp-exhausted-p st2) (return))
              (write-char #\Space s2) (%pprint-newline :fill s2)
              (%pprint-indent :block 0 s2)
              (multiple-value-bind (x d) (%pp-pop st2 s2)
                (when d (return))
                (write x :stream s2))
              (when (%pp-exhausted-p st2) (return))
              (write-char #\Space s2) (%pprint-newline :mandatory s2))))))))

;;; Tags at the block's indentation, forms one further in.
(defun %pp-tagbody-rest (s state)
  (loop
    (when (%pp-exhausted-p state) (return))
    (write-char #\Space s)
    (let ((x (multiple-value-bind (x done) (%pp-pop state s)
               (when done (return))
               x)))
      (%pprint-indent :block (if (atom x) 0 1) s)
      (%pprint-newline :linear s)
      (write x :stream s))))

(defun %pp-tagbody (stream list)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (unless (%pp-exhausted-p state)
        (multiple-value-bind (x done) (%pp-pop state s)
          (unless done
            (write x :stream s)
            (%pp-tagbody-rest s state)))))))

(defun %pp-dolist (stream list)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (block form
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (write x :stream s))
        (when (%pp-exhausted-p state) (return-from form))
        (%pprint-indent :block 3 s) (write-char #\Space s) (%pprint-newline :fill s)
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (%pp-format s "~:<~^~W~^ ~:_~:I~W~@{ ~_~W~}~:>" x))
        (%pp-tagbody-rest s state)))))

(defun %pp-do (stream list)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (block form
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (write x :stream s))
        (when (%pp-exhausted-p state) (return-from form))
        (write-char #\Space s) (%pprint-indent :current 0 s)
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (%pp-format s "~:<~@{~:<~^~W~^ ~@_~:I~W~@{ ~_~W~}~:>~^~:@_~}~:>" x))
        (when (%pp-exhausted-p state) (return-from form))
        (write-char #\Space s) (%pprint-newline :linear s)
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (%pprint-linear s x))
        (%pp-tagbody-rest s state)))))

(defun %pp-prog (stream list)
  (%pp-logical-block stream list "(" nil ")"
    (lambda (s state)
      (block form
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (write x :stream s))
        (when (%pp-exhausted-p state) (return-from form))
        (write-char #\Space s) (%pprint-newline :miser s)
        (multiple-value-bind (x done) (%pp-pop state s)
          (when done (return-from form))
          (%pprint-fill s x))
        (%pp-tagbody-rest s state)))))

;;; An extended LOOP: each clause keyword starts a line at the first clause.
(defun %pp-loop (stream list)
  (if (or (atom (cdr list)) (consp (cadr list)))
      (%pp-spread-fun-call stream list)
      (%pp-logical-block stream list "(" nil ")"
        (lambda (s state)
          (block form
            (multiple-value-bind (x done) (%pp-pop state s)
              (when done (return-from form))
              (write x :stream s))
            (when (%pp-exhausted-p state) (return-from form))
            (write-char #\Space s) (%pprint-indent :current 0 s)
            (multiple-value-bind (x done) (%pp-pop state s)
              (when done (return-from form))
              (write x :stream s))
            (loop
              (when (%pp-exhausted-p state) (return-from form))
              (write-char #\Space s)
              (multiple-value-bind (x done) (%pp-pop state s)
                (when done (return-from form))
                (when (and (symbolp x)
                           (member (symbol-name x)
                                   '("AND" "WITH" "FOR" "AS" "INITIALLY" "FINALLY" "DO" "DOING"
                                     "COLLECT" "COLLECTING" "APPEND" "APPENDING" "NCONC" "NCONCING"
                                     "COUNT" "COUNTING" "SUM" "SUMMING" "MAXIMIZE" "MAXIMIZING"
                                     "MINIMIZE" "MINIMIZING" "IF" "WHEN" "UNLESS" "END" "WHILE"
                                     "UNTIL" "REPEAT" "ALWAYS" "NEVER" "THEREIS")
                                   :test #'string=))
                  (%pprint-newline :mandatory s))
                (write x :stream s))))))))

(defun %pp-form-layout (head)
  (case head
    (lambda #'%pp-lambda)
    ((declare declaim) #'%pp-spread-fun-call)
    ((block catch return-from throw eval-when multiple-value-call multiple-value-prog1
      unwind-protect defconstant defparameter defstruct defvar multiple-value-setq prog1
      pprint-logical-block print-unreadable-object unless when with-compilation-unit
      with-simple-restart with-hash-table-iterator with-package-iterator
      with-input-from-string with-output-to-string with-open-file with-open-stream)
     #'%pp-block-form)
    ((flet labels macrolet) #'%pp-flet)
    ((function quote) #'%pp-quote)
    (if #'%pp-if)
    ((let let* symbol-macrolet) #'%pp-let)
    ((locally progn step time with-standard-io-syntax) #'%pp-progn)
    (progv #'%pp-progv)
    ((setq psetq setf psetf) #'%pp-setq)
    (tagbody #'%pp-tagbody)
    ((case ccase ecase) #'%pp-case)
    ((ctypecase etypecase typecase) #'%pp-typecase)
    ((define-modify-macro define-setf-expander defmacro defsetf deftype defun) #'%pp-defun)
    (defmethod #'%pp-defmethod)
    (defpackage #'%pp-defpackage)
    (destructuring-bind #'%pp-destructuring-bind)
    ((do do*) #'%pp-do)
    ((do-all-symbols do-external-symbols do-symbols dolist dotimes) #'%pp-dolist)
    ((multiple-value-bind prog2) #'%pp-prog2)
    ((prog prog*) #'%pp-prog)
    (loop #'%pp-loop)))

;;; Print OBJECT with its pprint dispatch function into OUT, FORMAT's
;;; buffer or a pretty stream. True when it did; false for no function.
;;; Only a pretty printer rendering into a string needs the starting
;;; column. Computing it for every ordinary ~A would rescan the entire
;;; current line on each PRINC. Padded output uses a separate buffer.
(defun %pp-dispatch-into (out object escape column-source &optional dispatch)
  (let ((function (or dispatch (and *print-pretty* (%pp-dispatch-function object)))))
    (when function
      ;; ~A prints as PRINC does: no escapes, and not readably.
      (let ((*print-escape* escape) (*print-readably* (and escape *print-readably*)))
        (if (stringp out)
            (let ((s (make-string-output-stream)) (*%pp-start-column* (%fmt-column column-source)))
              (funcall function s object)
              (let ((text (get-output-stream-string s)))
                (dotimes (i (length text)) (vector-push-extend (char text i) out))))
            (funcall function out object)))
      t)))
