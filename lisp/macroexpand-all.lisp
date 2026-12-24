;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; EGCL-EXT:MACROEXPAND-ALL, as in the old Evergreen: FORM with every
;;;; macro and symbol macro expanded, honouring lexical bindings and an
;;;; environment handle. A code walker over the CLtL2 environment
;;;; interface (EGCL-CLTL2). Quoted data is left alone, MACROLET and
;;;; SYMBOL-MACROLET disappear once their bodies are expanded, and
;;;; compiler macros are not expanded. Forms the compiler lowers directly
;;;; (DEFUN, SETF, MULTIPLE-VALUE-BIND and the like) are
;;;; walked by their own rules. Defining a macro inside the form
;;;; (DEFMACRO, DEFINE-COMPILER-MACRO) signals PROGRAM-ERROR: the walk
;;;; could not expand later uses of it.
(defpackage :egcl-macroexpand-all (:use :common-lisp))
(in-package :egcl-macroexpand-all)

;;; The expansion step and the CLtL2 operators belong to the resident
;;; compiler, which binds them in the code it compiles; the bundle's own
;;; code cannot call them. EVAL compiles the calls there, once.
(defvar *operators* nil)

(defun operators ()
  (or *operators*
      (setf *operators*
            (eval '(vector
                    (lambda (form env) (egcl-cltl2::%walk-expand-1 form env))
                    (lambda (env variables symbol-macros functions macros)
                      (egcl-cltl2:augment-environment
                       env :variable variables :symbol-macro symbol-macros
                           :function functions :macro macros))
                    (lambda (name lambda-list body env)
                      (egcl-cltl2:parse-macro name lambda-list body env))
                    (lambda (lambda env) (egcl-cltl2:enclose lambda env)))))))

(defun expand-1 (form env) (funcall (svref (operators) 0) form env))
(defun augment-environment (env &key variable symbol-macro function macro)
  (funcall (svref (operators) 1) env variable symbol-macro function macro))
(defun parse-macro (name lambda-list body env)
  (funcall (svref (operators) 2) name lambda-list body env))
(defun enclose (lambda env) (funcall (svref (operators) 3) lambda env))

(define-condition walk-error (program-error simple-condition) ()
  (:report (lambda (condition stream)
             (apply #'format stream (simple-condition-format-control condition)
                    (simple-condition-format-arguments condition)))))

(defun walk-error (control &rest arguments)
  (error 'walk-error :format-control control :format-arguments arguments))

;;; These definitions contain syntax that is not evaluated as code.
(defparameter *definitions*
  '(defpackage in-package deftype defstruct defclass defgeneric defmethod defsetf
    define-setf-expander define-modify-macro define-condition
    define-method-combination declaim))

(defun macroexpand-all (form &optional env)
  "FORM with every macro and symbol macro expanded in ENV."
  (handler-case (expand-1 nil env)
    (error () (walk-error "~S is not an environment" env)))
  (walk form env))

(defun walk (form env)
  (loop
    (multiple-value-bind (next expanded) (expand-1 form env)
      (unless expanded (return))
      (setf form next)))
  (cond ((atom form) form)
        ((not (symbolp (car form)))
         (if (and (consp (car form)) (eq (caar form) 'lambda))
             (cons (walk-lambda (car form) env) (walk-list (cdr form) env))
             form))
        (t (walk-compound form env))))

(defun walk-list (forms env) (mapcar (lambda (form) (walk form env)) forms))

(defun body-declarations (body)
  "The leading declarations of BODY, and the forms after them."
  (let ((declarations nil))
    (loop while (and (consp body) (consp (car body)) (eq (caar body) 'declare))
          do (push (pop body) declarations))
    (values (nreverse declarations) body)))

(defun walk-body (body env &key documentation)
  "BODY's declarations, an optional documentation string, then forms."
  (let ((head nil))
    (loop
      (cond ((and (consp body) (consp (car body)) (eq (caar body) 'declare))
             (push (pop body) head))
            ((and documentation (stringp (car body)) (cdr body))
             (push (pop body) head)
             (setf documentation nil))
            (t (return))))
    (append (nreverse head) (walk-list body env))))

(defun bind-variables (names env)
  ;; A lexical binding shadows any symbol macro of the same name.
  (if names (augment-environment env :variable names) env))

(defun walk-lambda-list (lambda-list env)
  "LAMBDA-LIST with its initforms walked, each in the scope of the
parameters before it, and the environment of its body."
  (let ((mode nil) (out nil))
    (flet ((bind (&rest names)
             (setf env (bind-variables (remove nil names) env))))
      (loop while lambda-list do
        (let ((item (if (consp lambda-list) (pop lambda-list)
                        ;; A dotted rest parameter.
                        (prog1 lambda-list (setf lambda-list nil)))))
          (cond ((member item lambda-list-keywords)
                 (setf mode item)
                 (push item out))
                ((and (consp item) (member mode '(&optional &key &aux)))
                 (destructuring-bind (spec &optional (init nil initp) (supplied nil suppliedp)) item
                   (let ((var (if (and (eq mode '&key) (consp spec)) (second spec) spec))
                         (walked (and initp (walk init env))))
                     (push (append (list spec) (and initp (list walked))
                                   (and suppliedp (list supplied)))
                           out)
                     (bind var supplied))))
                ((consp item)               ; a destructuring pattern
                 (multiple-value-bind (pattern inner) (walk-lambda-list item env)
                   (push pattern out)
                   (setf env inner)))
                (t (push item out) (bind item))))))
    (values (nreverse out) env)))

(defun walk-lambda (lambda env)
  (destructuring-bind (operator lambda-list &rest body) lambda
    (multiple-value-bind (lambda-list inner) (walk-lambda-list lambda-list env)
      (list* operator lambda-list (walk-body body inner :documentation t)))))

(defun local-macros (definitions env)
  (mapcar (lambda (definition)
            (destructuring-bind (name lambda-list &rest body) definition
              (list name (enclose (parse-macro name lambda-list body env) env))))
          definitions))

(defun splice-body (body)
  "BODY in place of a MACROLET or SYMBOL-MACROLET that has done its job."
  (multiple-value-bind (declarations forms) (body-declarations body)
    (cond (declarations `(locally ,@declarations ,@forms))
          ((and forms (null (cdr forms))) (car forms))
          (t `(progn ,@forms)))))

(defun walk-place (place env)
  ;; A symbol macro or macro place expands first, as SETF itself does.
  (loop
    (multiple-value-bind (next expanded) (expand-1 place env)
      (unless expanded (return))
      (setf place next)))
  (if (consp place)
      (cons (car place) (walk-list (cdr place) env))
      place))

(defun walk-pairs (pairs env walk-key)
  (loop for (key value) on pairs by #'cddr
        collect (funcall walk-key key env)
        collect (walk value env)))

(defun walk-tagbody (forms env)
  (mapcar (lambda (x) (if (atom x) x (walk x env))) forms))

(defun walk-compound (form env)
  (let ((operator (car form)))
    (case operator
      (quote form)
      (function
       (if (and (consp (second form)) (eq (car (second form)) 'lambda))
           (list 'function (walk-lambda (second form) env))
           form))
      (lambda (walk-lambda form env))
      ((progn locally) (cons operator (walk-body (cdr form) env)))
      ((block return-from eval-when)
       (list* operator (second form) (walk-list (cddr form) env)))
      (the (list 'the (second form) (walk (third form) env)))
      (go form)
      (load-time-value (list* operator (walk (second form) nil) (cddr form)))
      (tagbody (cons operator (walk-tagbody (cdr form) env)))
      (setq
       ;; A symbol macro assigned by SETQ is assigned as SETF would.
       (if (loop for (name) on (cdr form) by #'cddr
                 thereis (nth-value 1 (expand-1 name env)))
           (walk (cons 'setf (cdr form)) env)
           (cons operator (walk-pairs (cdr form) env (lambda (name env) (declare (ignore env)) name)))))
      (setf (cons operator (walk-pairs (cdr form) env #'walk-place)))
      ((let let*)
       (destructuring-bind (bindings &rest body) (cdr form)
         (let* ((inner env)
                (walked
                  (mapcar (lambda (binding)
                            (let* ((name (if (consp binding) (car binding) binding))
                                   (init (and (consp binding) (cdr binding)
                                              (list (walk (second binding)
                                                          (if (eq operator 'let*) inner env))))))
                              (when (eq operator 'let*) (setf inner (bind-variables (list name) inner)))
                              (if (consp binding) (cons name init) binding)))
                          bindings)))
           (when (eq operator 'let)
             (setf inner (bind-variables (mapcar (lambda (b) (if (consp b) (car b) b)) bindings) env)))
           (list* operator walked (walk-body body inner)))))
      (multiple-value-bind
       (destructuring-bind (names values-form &rest body) (cdr form)
         (list* operator names (walk values-form env)
                (walk-body body (bind-variables names env)))))
      ((dotimes dolist)
       (destructuring-bind ((name input &optional (result nil supplied)) &rest body) (cdr form)
         (let ((inner (bind-variables (list name) env)))
           (multiple-value-bind (decls forms) (body-declarations body)
             (list* operator
                    (list* name (walk input env) (when supplied (list (walk result inner))))
                    (append decls (walk-tagbody forms inner)))))))
      ((flet labels)
       (destructuring-bind (definitions &rest body) (cdr form)
         (let* ((inner (augment-environment env :function (mapcar #'car definitions)))
                (scope (if (eq operator 'labels) inner env)))
           (list* operator
                  (mapcar (lambda (definition)
                            (cons (car definition)
                                  (cdr (walk-lambda (cons 'lambda (cdr definition)) scope))))
                          definitions)
                  (walk-body body inner)))))
      (macrolet
       (destructuring-bind (definitions &rest body) (cdr form)
         (let ((inner (augment-environment env :macro (local-macros definitions env))))
           (splice-body (walk-body body inner)))))
      (symbol-macrolet
       (destructuring-bind (definitions &rest body) (cdr form)
         (let ((inner (augment-environment env :symbol-macro definitions)))
           (splice-body (walk-body body inner)))))
      (defun
       (destructuring-bind (name lambda-list &rest body) (cdr form)
         (list* operator name (cdr (walk-lambda (list* 'lambda lambda-list body) env)))))
      ((defvar defparameter defconstant)
       (if (cddr form)
           (list* operator (second form) (walk (third form) env) (cdddr form))
           form))
      ((defmacro define-compiler-macro)
       (walk-error "MACROEXPAND-ALL cannot expand a form that defines a macro: ~S" form))
      (t
       (if (member operator *definitions*)
           form
           ;; Special operators whose subforms are all evaluated (CATCH,
           ;; IF, PROGV, THROW, UNWIND-PROTECT, MULTIPLE-VALUE-CALL,
           ;; MULTIPLE-VALUE-PROG1), and ordinary calls.
           (cons operator (walk-list (cdr form) env)))))))

(let ((names '(macroexpand-all)))
  (import names :egcl-ext)
  (export names :egcl-ext))
