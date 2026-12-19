;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; What a Swank backend needs first: EGCL-EXT:FUNCTION-LAMBDA-LIST,
;;; function names in printed functions and in FUNCTION-LAMBDA-EXPRESSION,
;;; and EGCL-EXT:*INVOKE-DEBUGGER-HOOK*. tests/ports/run.sh expects
;;; SWANK-PASS.

(defpackage :swank-prerequisites-test (:use :cl))
(in-package :swank-prerequisites-test)

(defvar *failures* 0)
(defmacro check (name form expected)
  `(let ((actual (handler-case ,form
                   (error (e) (list :error (type-of e) (princ-to-string e))))))
     (unless (equal actual ,expected)
       (incf *failures*)
       (format t "FAIL ~A: ~S, expected ~S~%" ,name actual ,expected))))

(defun two (a b) (list a b))
(defun opt (a &optional b c) (list a b c))
(defun rest-args (a &rest more) (list a more))
(defun keys (&key x) x)
(defgeneric shape (object size &key scale))
(defun (setf thing) (value object) (list value object))

(defun arg-names (list)
  (mapcar (lambda (x) (if (member x lambda-list-keywords) x (symbol-name x))) list))

(check :lambda-list-two (arg-names (egcl-ext:function-lambda-list 'two)) '("A" "B"))
(check :lambda-list-optional (arg-names (egcl-ext:function-lambda-list #'opt))
       '("A" &optional "B" "C"))
(check :lambda-list-rest (arg-names (egcl-ext:function-lambda-list 'rest-args)) '("A" &rest "MORE"))
(check :lambda-list-key (arg-names (egcl-ext:function-lambda-list 'keys)) '(&key "X"))
;; Code DEFUN did not make keeps only its argument counts.
(setf (fdefinition 'made) (lambda (p q &optional r) (list p q r)))
(check :lambda-list-arity (arg-names (egcl-ext:function-lambda-list 'made))
       '("ARG0" "ARG1" &optional "ARG2"))
(check :lambda-list-generic (egcl-ext:function-lambda-list 'shape) '(object size &key scale))
(check :lambda-list-macro (multiple-value-list (egcl-ext:function-lambda-list 'when)) '(nil nil))
(check :lambda-list-unbound (multiple-value-list (egcl-ext:function-lambda-list 'no-such-function)) '(nil nil))

(check :fle-name (nth-value 2 (function-lambda-expression #'two)) 'two)
(check :fle-setf-name (nth-value 2 (function-lambda-expression #'(setf thing))) '(setf thing))
(check :fle-library-name (nth-value 2 (function-lambda-expression #'mapcar)) 'mapcar)
(check :fle-anonymous (nth-value 2 (function-lambda-expression (lambda (x) x))) nil)
(check :print-name (prin1-to-string #'two) "#<FUNCTION TWO>")
(check :print-library (prin1-to-string #'car) "#<FUNCTION CAR>")
(check :print-anonymous (prin1-to-string (lambda (x) x)) "#<FUNCTION>")

;; The hook runs before *DEBUGGER-HOOK*, bound to NIL, for ERROR, BREAK and
;; INVOKE-DEBUGGER, and also for errors no handler takes.
(defun hooked (thunk)
  (catch 'hooked
    (let ((egcl-ext:*invoke-debugger-hook*
            (lambda (condition hook)
              (throw 'hooked (list (type-of condition) (functionp hook) egcl-ext:*invoke-debugger-hook*)))))
      (funcall thunk))))
(check :hook-invoke-debugger (hooked (lambda () (invoke-debugger (make-condition 'simple-error)))) '(simple-error t nil))
(check :hook-break (hooked (lambda () (break "stop"))) '(simple-condition t nil))
(check :hook-order
       (catch 'hooked
         (let* ((order nil)
                (egcl-ext:*invoke-debugger-hook* (lambda (c h) (declare (ignore c h)) (push :invoke order)))
                (*debugger-hook* (lambda (c h) (declare (ignore c h)) (push :debugger order)
                                   (throw 'hooked (reverse order)))))
           (invoke-debugger (make-condition 'simple-error))))
       '(:invoke :debugger))
(defvar *unhandled* nil)
(catch 'out
  (let ((egcl-ext:*invoke-debugger-hook*
          (lambda (condition hook) (declare (ignore hook))
            (setf *unhandled* (type-of condition))
            (throw 'out nil))))
    (error "unhandled")))
(check :hook-unhandled-error *unhandled* 'simple-error)
(check :hook-handled (hooked (lambda () (handler-case (error "caught") (error () :handled)))) :handled)

(format t "~:[SWANK-FAIL~;SWANK-PASS~]~%" (zerop *failures*))
