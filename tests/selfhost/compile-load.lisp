;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Run in a scratch directory. Use fresh names so source LOAD or a
;;; previous compilation cannot supply the classes being tested.
(defun compile-source (text)
  (with-open-file (out "sample.lisp" :direction :output :if-exists :supersede)
    (write-string text out))
  (multiple-value-bind (path warnings failure) (compile-file "sample.lisp" :verbose nil)
    (declare (ignore warnings))
    (assert (and path (not failure)))
    path))

;;; #2082. The first DEFCLASS establishes the forward reference at LOAD.
(load (compile-source "(defclass child (later) ())
                       (defmethod describe-child ((x later)) :later)
                       (defclass later () ())"))
(assert (eq :later (describe-child (make-instance 'child))))
(let ((file (compile-source "(defmethod unresolved ((x unknown-class)) x)
                             (defclass unknown-class () ())")))
  (assert (handler-case (progn (load file) nil)
            (error (c) (search "UNKNOWN-CLASS" (princ-to-string c))))))

;;; #2083. Delegate the standard conditional to a different stream.
(defun delegate-conditional (stream char arg)
  (let* ((standard (get-dispatch-macro-character #\# char (copy-readtable nil)))
         (feature (read stream t nil t))
         (combined (make-concatenated-stream
                    (make-string-input-stream (format nil "~S " feature)) stream)))
    (funcall standard combined char arg)))

(let ((*readtable* (copy-readtable nil)))
  (dolist (char '(#\+ #\-))
    (set-dispatch-macro-character #\# char 'delegate-conditional))
  (load (compile-source "(defmacro kept (x) `(list #-absent (list ,x) ,x))
                         (defmacro skipped (x) `(list #+absent (list ,x) ,x))
                         (defmacro spliced (x) `(list #+egcl (list ,@x)))")))
(assert (equal (eval '(kept 42)) '((42) 42)))
(assert (equal (eval '(skipped 42)) '(42)))
(assert (equal (eval '(spliced (1 2))) '((1 2))))

;;; #2085. DEFINE-CONDITION can run in the compiler and on every LOAD.
(let ((file (compile-source
             "(define-condition top-error (error) ())
              (unless (fboundp 'absent) (define-condition nested-error (error) ()))
              (eval-when (:compile-toplevel :load-toplevel :execute)
                (unless (fboundp 'absent) (define-condition both-error (error) ())))")))
  (load file)
  (let* ((names '(top-error nested-error both-error))
         (classes (mapcar #'find-class names)))
    (load file)
    (load "sample.lisp")
    (load "sample.lisp")
    (assert (every #'eq classes (mapcar #'find-class names)))))
(dotimes (i 2)
  (eval '(define-condition eval-error (error) ((a :initarg :a :reader eval-error-a)))))
(assert (= 42 (eval-error-a (make-condition 'eval-error :a 42))))
(assert (handler-case (progn (eval '(define-condition eval-error (error) ())) nil)
          (error (c) (search "slots" (princ-to-string c)))))
(assert (= 7 (eval-error-a (make-condition 'eval-error :a 7))))
(eval '(define-condition eval-error (error)
         ((a :initform (+ 40 2) :reader eval-error-a))
         (:report (lambda (c out) (format out "updated ~D" (eval-error-a c))))))
(assert (equal "updated 42" (princ-to-string (make-condition 'eval-error))))
;;; #2103. A macro call that is one object in two places is expanded in
;;; each environment, under EVAL, LOAD of source and COMPILE-FILE.
(defvar *place-text*
  "(define-symbol-macro %place-flag% nil)
   (defmacro place (&environment env)
     (if (macroexpand-1 '%place-flag% env) :inside :outside))
   (defmacro both-places (&body body)
     `(list (symbol-macrolet ((%place-flag% t)) ,@body) (progn ,@body)))
   (defun places () (both-places (place)))")
(load (compile-source *place-text*))
(assert (equal (places) '(:inside :outside)))
(fmakunbound 'places)
(load "sample.lisp")
(assert (equal (places) '(:inside :outside)))
(assert (equal (eval '(both-places (place))) '(:inside :outside)))

;;; #2104. A later expander in the file reads the constant's value cell.
(load (compile-source "(defmacro cell-value (name) (symbol-value name))
                       (eval-when (:compile-toplevel :load-toplevel :execute)
                         (defconstant +compiled-constant+ 7))
                       (defun constant-cell () (cell-value +compiled-constant+))"))
(assert (= 7 (constant-cell)))

;;; #2105. The report names the package that does not exist.
(assert (search "\"NO-SUCH-PACKAGE\" does not designate any package"
                (handler-case (find-symbol "X" "NO-SUCH-PACKAGE")
                  (package-error (c) (princ-to-string c)))))
(write-line "COMPILE-LOAD-OK")
