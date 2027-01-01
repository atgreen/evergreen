;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; User units resolve names through their live Lisp package registry.
;;; The shared reader follows this adapter in the private reader package.
(declaim (special *labels* *source-offsets* *suppress* *depth* *reading-line*
                  *feature-expression* +skip+ +dot+ +end+ *form-start*))

(defun binary32-value (bits) (egcl-prim:bits-single bits))
(defun binary64-value (low high) (egcl-prim:words-double low high))

;;; Public reads have no compiler callback. A nested, non-recursive
;;; READ starts its own context even inside a source reader macro.
(defstruct world features feature-reader evaluator literal-validator recursive-reader)

(defun read-physical-path (world text)
  (declare (ignore world))
  (pathname text))

;;; User macro characters live in the current readtable.
(defun reader-macro (world char &optional sub)
  (declare (ignore world))
  (%user-reader-macro char sub))

(defun reader-terminator-p (world char)
  (declare (ignore world))
  (%user-terminator-p char))

(defun target-symbol (world package name &optional internal local)
  (declare (ignore world local))
  (let ((pkg (if package (find-package package) *package*)))
    (unless pkg (error (%reader-package-error package nil)))
    (multiple-value-bind (symbol status) (find-symbol name pkg)
      (cond ((eq status :external) symbol)
            ((or (not package) internal (eq pkg (find-package "KEYWORD")))
             (intern name pkg))
            (t (error (%reader-package-error pkg name)))))))

;;; A world for READ: #. evaluates in the global environment when
;;; *READ-EVAL* is true, and any object may be read. EVAL is resolved
;;; when #. runs, since this library links before it.
(defun %reader-world ()
  (make-world :features *features*
              :evaluator (lambda (form) (funcall 'eval form))
              :literal-validator (lambda (world value) (declare (ignore world)) value)))

(defun %read-from-string (text &optional (errorp t) value &key (start 0) end preserve-whitespace)
  (let ((*source-offsets* nil) (*reading-line* nil) (*form-start* nil)
        (+skip+ (list nil)) (+dot+ (list nil)) (+end+ (list nil)))
    (read-text (%reader-world) text errorp value start end
               preserve-whitespace *read-suppress*)))

(defun %read-stream (stream errorp value recursive consume)
  (declare (special egcl-prim::*recursive-reader*))
  (setf stream (if (eq stream t) *terminal-io* (or stream *standard-input*)))
  (when (and recursive (boundp 'egcl-prim::*recursive-reader*) egcl-prim::*recursive-reader*)
    (return-from %read-stream (funcall egcl-prim::*recursive-reader* stream errorp value t consume)))
  (let ((*source-offsets* nil) (*reading-line* nil) (*form-start* nil)
        (+skip+ (list nil)) (+dot+ (list nil)) (+end+ (list nil)))
    (read-target (%reader-world) stream errorp value consume *read-suppress* recursive)))

(defun %read-preserving-whitespace (&optional stream (errorp t) value recursive)
  (%read-stream stream errorp value recursive nil))

(defun %read (&optional stream (errorp t) value recursive)
  (%read-stream stream errorp value recursive t))

;;; Read forms until CHAR, which is consumed. Whitespace before it is skipped.
;;; A macro character is called here, not through READ: when it returns no
;;; values, as #+ does for a skipped form, the next character may be CHAR,
;;; and READ would read past it (a readtable such as cl-interpol's reads
;;; lists through this function).
(defun %read-delimited-list (char &optional stream recursive)
  (declare (ignore recursive))
  (let* ((in (if (eq stream t) *terminal-io* (or stream *standard-input*)))
         (head (cons nil nil)) (tail head))
    (loop while t do
      (let ((next (peek-char t in)))
        (when (eq next char)
          (read-char in)
          (return-from %read-delimited-list (cdr head)))
        (let* ((macro (get-macro-character next))
               (values (if macro
                           (multiple-value-list (funcall macro in (read-char in)))
                           (list (%read in t nil t)))))
          (when values
            (let ((cell (list (car values))))
              (setf (cdr tail) cell)
              (setf tail cell))))))))
