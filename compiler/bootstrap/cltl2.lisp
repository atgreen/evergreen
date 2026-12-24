;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Compile-time target queries. All names below are resolved in the
;;; session's package world, including CLtL2 extension symbols.
(in-package #:egcl.xc)

(defun cltl2-name (s name)
  (target-symbol (session-world s) "EGCL-CLTL2" name))

(defun variable-information (name env)
  (let* ((s (environment-session env)) (entry (variable-entry env name)))
    (values (cond ((known-constant-p s name) :constant)
                  ((globally-special-p s name) :special)
                  (t (second entry)))
            (fifth entry) (copy-tree (fourth entry)))))

(defun function-information (name env)
  (let* ((s (environment-session env))
         (macro (assoc name (environment-macros env)))
         (local (member name (environment-shadowed env) :test #'equal))
         (policy (assoc name (environment-inlining env) :test #'equal))
         (facts (cdr (assoc name (environment-function-facts env) :test #'equal))))
    (when policy (push (cons 'inline (cdr policy)) facts))
    (values
     (cond (macro :macro)
           (local :function)
           ((gethash name (session-macros s)) :macro)
           ((or (gethash name (session-functions s))
                (gethash name (session-helpers s))
                (assoc 'ftype facts)
                (member name '(+ - * / = < > <= >= cons car cdr list eq eql equal)))
            :function)
           ((or (member name '(if let let* progn locally quote function the))
                (and (symbolp name) (equal "COMMON-LISP" (symbol-home (session-world s) name))
                     (member (symbol-name name)
                             '("BLOCK" "RETURN-FROM" "GO" "TAGBODY" "UNWIND-PROTECT"
                               "FLET" "LABELS" "MACROLET" "SYMBOL-MACROLET" "EVAL-WHEN" "CATCH" "THROW"
                               "MULTIPLE-VALUE-PROG1") :test #'equal)))
            :special-form))
     (not (null (or macro local))) (copy-tree facts))))

(defun declaration-information (name env)
  (case name
    (optimize (copy-tree (environment-policy env)))
    (declaration (copy-list (environment-declaration-names env)))
    (otherwise (copy-tree (cdr (assoc name (environment-user-declarations env)))))))

(defun add-binding-fact (env kind name key value)
  (ecase kind
    (:variable
     (destructuring-bind (&optional prior kind expansion facts local)
         (variable-entry env name)
       (declare (ignore prior))
       (push (list name kind expansion (acons key value (remove key facts :key #'car)) local)
             (environment-variables env))))
    (:function
     (let ((facts (cdr (assoc name (environment-function-facts env) :test #'equal))))
       (push (cons name (acons key value (remove key facts :key #'car)))
             (environment-function-facts env))))))

;; CLHS Figure 4-2. Each may stand for (TYPE NAME ...) in a declaration.
(defparameter +standard-type-names+
  '("ARITHMETIC-ERROR" "ARRAY" "ATOM" "BASE-CHAR" "BASE-STRING" "BIGNUM" "BIT"
    "BIT-VECTOR" "BOOLEAN" "BROADCAST-STREAM" "BUILT-IN-CLASS" "CELL-ERROR"
    "CHARACTER" "CLASS" "COMPILED-FUNCTION" "COMPLEX" "CONCATENATED-STREAM"
    "CONDITION" "CONS" "CONTROL-ERROR" "DIVISION-BY-ZERO" "DOUBLE-FLOAT"
    "ECHO-STREAM" "END-OF-FILE" "ERROR" "EXTENDED-CHAR" "FILE-ERROR" "FILE-STREAM"
    "FIXNUM" "FLOAT" "FLOATING-POINT-INEXACT" "FLOATING-POINT-INVALID-OPERATION"
    "FLOATING-POINT-OVERFLOW" "FLOATING-POINT-UNDERFLOW" "FUNCTION"
    "GENERIC-FUNCTION" "HASH-TABLE" "INTEGER" "KEYWORD" "LIST" "LOGICAL-PATHNAME"
    "LONG-FLOAT" "METHOD" "METHOD-COMBINATION" "NIL" "NULL" "NUMBER" "PACKAGE"
    "PACKAGE-ERROR" "PARSE-ERROR" "PATHNAME" "PRINT-NOT-READABLE" "PROGRAM-ERROR"
    "RANDOM-STATE" "RATIO" "RATIONAL" "READER-ERROR" "READTABLE" "REAL"
    "RESTART" "SEQUENCE" "SERIOUS-CONDITION" "SHORT-FLOAT" "SIGNED-BYTE"
    "SIMPLE-ARRAY" "SIMPLE-BASE-STRING" "SIMPLE-BIT-VECTOR" "SIMPLE-CONDITION"
    "SIMPLE-ERROR" "SIMPLE-STRING" "SIMPLE-TYPE-ERROR" "SIMPLE-VECTOR"
    "SIMPLE-WARNING" "SINGLE-FLOAT" "STANDARD-CHAR" "STANDARD-CLASS"
    "STANDARD-GENERIC-FUNCTION" "STANDARD-METHOD" "STANDARD-OBJECT"
    "STORAGE-CONDITION" "STREAM" "STREAM-ERROR" "STRING" "STRING-STREAM"
    "STRUCTURE-CLASS" "STRUCTURE-OBJECT" "STYLE-WARNING" "SYMBOL"
    "SYNONYM-STREAM" "T" "TWO-WAY-STREAM" "TYPE-ERROR" "UNBOUND-SLOT"
    "UNBOUND-VARIABLE" "UNDEFINED-FUNCTION" "UNSIGNED-BYTE" "VECTOR" "WARNING"))

(defun declaration-type-name-p (s name &optional compound)
  (or (tag-kind s name #'first)
      (and (symbolp name)
           (member (symbol-name name)
                   (if compound
                       (append '("AND" "OR" "NOT" "MEMBER" "EQL" "SATISFIES" "MOD")
                               +standard-type-names+)
                       +standard-type-names+)
                   :test #'equal)
           (eq name (standard-name s (symbol-name name))))
      (gethash name (session-types s))
      (gethash name (session-layouts s))
      (assoc name (world-class-plans (session-world s)))
      (assoc name (world-condition-plans (session-world s)))
      (assoc name (session-compile-conditions s))))

(defun check-new-type-name (s name)
  (when (member name (environment-declaration-names (session-root s)))
    (error "~S already names a declaration" name)))

(defun record-declaration (env spec)
  ;; ENV is a fresh overlay. No shared list cells are mutated.
  (let* ((s (environment-session env)) (key (car spec))
         (handler (gethash key (session-declarations s))))
    (case key
      (optimize
       (dolist (quality (cdr spec))
         (destructuring-bind (name level) (if (symbolp quality) (list quality 3) quality)
           (check-type level (integer 0 3))
           (unless (assoc name (environment-policy env)) (error "Unknown quality ~S" name))
           (setf (environment-policy env)
                 (substitute (list name level) name (environment-policy env) :key #'car)))))
      (declaration
       (dolist (name (cdr spec))
         (check-type name symbol)
         (when (declaration-type-name-p s name)
           (error "~S already names a type" name))
         (pushnew name (environment-declaration-names env))))
      (ftype
       (dolist (name (cddr spec)) (add-binding-fact env :function name key (second spec))))
      ((ignore ignorable dynamic-extent)
       (dolist (name (cdr spec))
         (if (and (consp name) (eq 'function (car name)))
             (add-binding-fact env :function (second name) key t)
             (add-binding-fact env :variable name key t))))
      (otherwise
       (cond (handler
              (multiple-value-bind (kind info) (invoke-expander handler spec env)
                (ecase kind
                  (:declare (push info (environment-user-declarations env)))
                  ((:variable :function)
                   (dolist (fact info) (apply #'add-binding-fact env kind fact))))))
             ((member key (environment-declaration-names env)))
             ;; A type specifier abbreviates (TYPE specifier . names): a
             ;; type name, or a compound specifier such as (INTEGER 0 25)
             ;; or (OR NULL FIXNUM), CLHS 3.3.3.
             ((if (consp key)
                  (declaration-type-name-p s (car key) t)
                  (declaration-type-name-p s key))
              (dolist (name (cdr spec))
                (add-binding-fact env :variable name 'type key)))
             (t (warn "Unrecognized declaration ~S" spec)))))))

(defun augment-environment (env &key variable symbol-macro function macro declare)
  (let ((next (copy-environment env)))
    (dolist (name variable) (setf next (bind-variable next name :lexical)))
    (loop for (name expansion) in symbol-macro do
      (setf next (bind-variable next name :symbol-macro expansion)))
    (dolist (name function)
      (push name (environment-shadowed next))
      (setf (environment-macros next) (remove name (environment-macros next) :key #'car))
      (push (list name) (environment-function-facts next)))
    (loop for (name fn) in macro do
      (check-type fn function)
      (push (cons name fn) (environment-macros next)))
    (apply-declarations next declare)))

(defun install-cltl2 (s)
  ;; The code walker handles binding forms in source syntax. Keep public
  ;; MACROEXPAND-1's lowering of built-in macros out of its expansion loop.
  (setf (gethash (target-symbol (session-world s) "EGCL-CLTL2" "%WALK-EXPAND-1" t)
                 (session-helpers s))
        (lambda (form env)
          (expansion-step form (checked-environment s env) nil)))
  (flet ((install (name fn) (setf (gethash (cltl2-name s name) (session-helpers s)) fn)))
    (loop for (name fn) in (list (list "VARIABLE-INFORMATION" #'variable-information)
                                 (list "FUNCTION-INFORMATION" #'function-information)
                                 (list "DECLARATION-INFORMATION" #'declaration-information))
          do (let ((query fn))
               (install name (lambda (name &optional env)
                               (funcall query name (checked-environment s env))))))
    (install "AUGMENT-ENVIRONMENT"
             (lambda (env &rest options)
               (apply #'augment-environment (checked-environment s env) options)))
    (install "PARSE-MACRO"
             (lambda (name args body &optional env)
               (checked-environment s env)
               (expander-lambda s args body nil name)))
    (install "ENCLOSE"
             (lambda (form &optional env)
               (unless (eq (first form) 'lambda) (error "Expected a lambda expression"))
               (compile-helper s (second form) (cddr form) (checked-environment s env))))))
