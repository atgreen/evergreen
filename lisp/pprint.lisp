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
  (let ((s (cond ((null stream) *standard-output*) ((eq stream t) *terminal-io*) (t stream))))
    (if (and (%output-p s) (not (%pp-p (%output-target s))))
        (let ((target (%output-target s)))
          (cond ((stringp target)
                 (let ((newline (position #\Newline target :from-end t)))
                   (if newline (- (length target) newline 1) (length target))))
                ((null target)
                 (let ((col 0))
                   (dolist (chunk (%output-chunks s) col)
                     (let ((newline (position #\Newline chunk :from-end t)))
                       (if newline
                           (return (+ col (- (length chunk) newline 1)))
                           (setf col (+ col (length chunk))))))))
                (t 0)))
        0)))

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
;;; same block, plus SUFFIX if the block ends first.
(defun %pp-section-width (items suffix)
  (let ((w 0))
    (dolist (x items (+ w (length (or suffix ""))))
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
             (newline (indent)
               (setf lines (+ lines 1))
               (when (and limit (>= lines limit))
                 ;; *PRINT-LINES*: end the last line with " ..", then close
                 ;; every open block.
                 (trim)
                 (emit " ..")
                 (dolist (s suffixes) (emit s))
                 (throw '%pp-lines nil))
               ;; A line taken at a conditional newline loses its trailing blanks.
               (trim)
               (emit (string #\Newline))
               (dolist (p (reverse prefixes))
                 (pad (car p))
                 (emit (cdr p)))
               (pad indent))
             (render (block)
               (let ((broke nil) (section-broke nil)
                     (start col))
                 (emit (or (%pp-block-per-line block) (%pp-block-prefix block) ""))
                 (when (%pp-block-per-line block)
                   (push (cons start (%pp-block-per-line block)) prefixes))
                 (push (or (%pp-block-suffix block) "") suffixes)
                 (let* ((base col) (indent base)
                        (items (%pp-block-items block))
                        (fits (<= (+ col (%pp-width-of items (%pp-block-suffix block))) margin))
                        (miser-p (and miser (>= base (- margin miser)))))
                   (loop while items do
                     (let ((item (pop items)))
                       (cond ((stringp item)
                              (emit item)
                              (when (find #\Newline item) (setf broke t section-broke t)))
                             ((%pp-block-p item)
                              (when (render item) (setf broke t section-broke t)))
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
                                                     (+ colnum (* colinc (ceiling (- here colnum) colinc))))
                                                    (t here))))))))
                             (t
                              (let ((kind (second item)))
                                (when (case kind
                                        (:mandatory t)
                                        (:linear (not fits))
                                        (:miser (and miser-p (not fits)))
                                        (:fill (or (and miser-p (not fits)) section-broke
                                                   (> (+ col (%pp-section-width items (%pp-block-suffix block)))
                                                      margin))))
                                  (newline indent)
                                  (setf broke t)))
                              (setf section-broke nil)))))
                   (pop suffixes)
                   (emit (or (%pp-block-suffix block) ""))
                   (when (%pp-block-per-line block) (pop prefixes))
                   broke))))
      (catch '%pp-lines (render root))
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

(defun %pp-labelled-block (dest object prefix per-line suffix function)
  (let ((label (and (%circle-labels) object (gethash object (%circle-labels)))))
    (cond (label (%send dest (format nil "#~D#" label)))
          (t
           (when (and (%circle-counts) object (> (gethash object (%circle-counts) 0) 1))
             (let ((n (+ (car (%circle-next)) 1)))
               (setf (car (%circle-next)) n (gethash object (%circle-labels)) n)
               (%send dest (format nil "#~D=" n))))
           (let ((stream (%pp-start dest prefix per-line suffix))
                 (*%pp-level* (+ (%pp-level) 1)))
             (unwind-protect (funcall function stream (%pp-state object))
               (%pp-end stream)))))))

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
  (%pprint-elements stream list colon-p :fill tabsize))
