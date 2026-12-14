;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Host-only experiment. Deliberately tiny target and reader subset.
(defpackage #:eg2.xc.probe
  (:use)
  ;; Explicit host support imports. Target-sensitive names below stay private.
  (:import-from #:cl #:nil #:t #:quote #:function #:lambda #:defun #:defvar
   #:defconstant #:let #:let* #:case #:ecase #:cond #:and #:or #:not #:when
   #:unless #:multiple-value-bind #:if #:assert #:destructuring-bind #:declare #:ignore #:integerp #:<=
   #:fixnum #:unsigned-byte #:equal #:eq #:list #:car #:cdr #:cons #:atom
   #:consp #:member #:mapcar #:gensym #:peek-char #:read #:symbolp
   #:symbol-package #:symbol-name #:find-package #:find-symbol #:error
   #:*package* #:*readtable* #:*read-eval* #:copy-readtable #:compile
   #:set-macro-character #:read-from-string #:funcall #:format)
  (:shadow #:most-positive-fixnum #:call-arguments-limit #:typep
           #:upgraded-array-element-type #:*features*))
(in-package #:eg2.xc.probe)
(defvar *features* '(:eg2-probe))
(defconstant most-positive-fixnum 127)
(defconstant call-arguments-limit 512)
(defun typep (x type)
  (ecase type (fixnum (and (integerp x) (<= -128 x most-positive-fixnum)))))
(defun upgraded-array-element-type (type)
  (assert (equal type '(unsigned-byte 7)))
  t)

;; Lower one level of list backquote directly to portable constructors.
;; Reject nesting, splices and dotted tails outside this experiment.
(defvar *inside* nil)
(defvar *comma-token* (gensym))
(defun comma-reader (in ch)
  (declare (ignore ch))
  (assert (and *inside* (not (member (peek-char nil in) '(#\@ #\.)))))
  (cons *comma-token* (read in t nil t)))
(defun constructor (x)
  (cond ((atom x) (list 'quote x))
        ((eq (car x) *comma-token*) (cdr x))
        (t (cons 'list (mapcar #'constructor x)))))
(defun backquote-reader (in ch)
  (declare (ignore ch))
  (assert (not *inside*))
  (let ((*inside* t)) (constructor (read in t nil t))))
;; The fixture only reads acyclic lists. Remap explicit CL: spellings too.
(defun facade-form (form)
  (cond ((consp form) (cons (facade-form (car form)) (facade-form (cdr form))))
        ((and (symbolp form) (eq (symbol-package form) (find-package :cl)))
         (multiple-value-bind (symbol status)
             (find-symbol (symbol-name form) :eg2.xc.probe)
           (unless status (error "Unmapped host symbol ~S" form))
           symbol))
        (t form)))
(defun probe-read (text)
  (let ((*package* (find-package :eg2.xc.probe))
        (cl:*features* *features*)
        (*read-eval* nil)
        (*readtable* (copy-readtable nil)))
    (set-macro-character #\` #'backquote-reader)
    (set-macro-character #\, #'comma-reader)
    (facade-form (read-from-string text))))

(let* ((body (probe-read
              "(lambda (form)
                 (destructuring-bind (op arg) form
                   (case op
                     (quote
                       `(list ,(typep arg 'fixnum) ,most-positive-fixnum
                              ,call-arguments-limit
                              ,(upgraded-array-element-type '(unsigned-byte 7))
                              #+eg2-probe :target #-eg2-probe :host))
                     (otherwise (error \"Wrong symbol identity\")))))"))
       (expander (compile nil body)))
  (assert (eq (car (probe-read "'x")) 'quote))
  (assert (not (eq (probe-read "typep") 'cl:typep)))
  (assert (eq (probe-read "cl:typep") 'typep))
  (assert (cl:handler-case (cl:progn (probe-read "cl:make-instances-obsolete") nil) (error () t)))
  (assert (eq (probe-read "common-lisp:call-arguments-limit") 'call-arguments-limit))
  (assert (cl:typep 128 'fixnum))
  (assert (equal (funcall expander (probe-read "'128"))
                 '(list nil 127 512 t :target)))
  (assert (equal (funcall expander (probe-read "'127"))
                 '(list t 127 512 t :target)))
  (assert (equal (probe-read "(#+sbcl :leak #-sbcl :ok)") '(:ok)))
  (assert (not (eq (probe-read "#:x") (probe-read "#:x"))))
  (format t "Host isolation probe passed.~%"))
