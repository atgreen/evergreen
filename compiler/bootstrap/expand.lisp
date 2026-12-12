;;; The stage-zero driver compiles expander code on SBCL, never target calls.
(in-package #:egcl.xc)

(defstruct (session (:constructor %session (world)))
  world on-action seed-definitions root
  (functions (make-hash-table :test #'equal))
  (declarations (make-hash-table))
  (format-plans (make-array 8 :adjustable t :fill-pointer 0))
  (string-pool (make-array 8 :adjustable t :fill-pointer 0))
  (symbol-pool (make-array 8 :adjustable t :fill-pointer 0))
  (constants (make-hash-table))
  (helpers (make-hash-table))
  (macros (make-hash-table))
  (compiler-macros (make-hash-table :test #'equal))
  (types (make-hash-table))
  (actions (make-array 16 :adjustable t :fill-pointer 0)))

(defstruct (environment (:constructor environment (session &key shadowed notinline)))
  session shadowed notinline inlining macros variables extent
  function-facts user-declarations declaration-names
  (policy '((speed 1) (safety 1) (debug 1) (space 1) (compilation-speed 1))))

(defvar *source-environment* nil)
(defvar *source-form* nil)

(defun standard-name (s name)
  (target-symbol (session-world s) "CL" name))

(defun known-constant-p (s form)
  (cond ((symbolp form)
         (or (keywordp form) (eq form t) (null form)
             (nth-value 1 (gethash form (session-constants s)))))
        ((consp form) (and (eq (car form) 'quote) (= 2 (length form))))
        (t t)))

(defun target-implementation-type () "Evergreen Common Lisp")

(defun new-session (&optional (world (make-world)))
  (let ((s (%session world)))
    (loop for name in '("MOST-POSITIVE-FIXNUM" "MOST-NEGATIVE-FIXNUM" "CALL-ARGUMENTS-LIMIT")
          for value in (list (1- (ash 1 62)) (- (ash 1 62)) (ash 1 30))
          do (setf (gethash (standard-name s name) (session-constants s)) value))
    (setf (gethash (standard-name s "LISP-IMPLEMENTATION-TYPE") (session-helpers s))
          #'target-implementation-type)
    (setf (gethash (standard-name s "VALUES") (session-helpers s)) #'values
          (gethash (standard-name s "FUNCALL") (session-helpers s)) #'funcall
          (gethash (standard-name s "APPLY") (session-helpers s)) #'apply
          (gethash (standard-name s "ERROR") (session-helpers s)) #'error)
    (setf (session-root s) (environment s))
    (install-environment-helpers s)
    (install-cltl2 s)
    s))

(defun binding-order (s a b)
  (let ((pa (symbol-home (session-world s) a))
        (pb (symbol-home (session-world s) b)))
    (if (equal pa pb) (string< (symbol-name a) (symbol-name b))
        (string< pa pb))))

(defun compile-helper (s args body &optional env)
  ;; Only expose definitions with a compile-time effect. Do not install
  ;; target function or value bindings in the global host environment.
  (let ((bindings nil) (constants nil) (names nil))
    (maphash (lambda (name fn)
               (declare (ignore fn))
               (push name names))
             (session-helpers s))
    (dolist (name (sort names (lambda (a b) (binding-order s a b))))
      (let ((rest (gensym)))
        (push `(,name (&rest ,rest)
                      (apply (gethash ',name ',(session-helpers s)) ,rest))
              bindings)))
    (maphash (lambda (name value) (push `(,name ',value) constants))
             (session-constants s))
    ;; Enclosed code may expand local macros during host compilation.
    ;; Give expanders a target view, never the host lexical environment.
    (when (and env (environment-macros env))
      (let ((seen nil) (locals nil))
        (loop for (name . fn) in (environment-macros env) unless (member name seen)
              do (push name seen)
                 (let ((whole (gensym)) (args (gensym)))
                   (push `(,name (&whole ,whole &rest ,args)
                                  (declare (ignore ,args))
                                  (invoke-expander ',fn ,whole ',env)) locals)))
        (setf body `((macrolet ,locals ,@body)))))
    (let ((form `(lambda ,args
                   (flet ,bindings
                     (symbol-macrolet
                         (,@(sort constants (lambda (a b) (binding-order s (car a) (car b))))
                          (,(standard-name s "*FEATURES*") ',(world-features (session-world s))))
                       (locally ,@body))))))
      (multiple-value-bind (fn warnings failed) (compile nil form)
        (declare (ignore warnings))
        (when failed (error "Failed to compile target helper ~S" body))
        fn))))

(defun expander-lambda (s lambda-list body compiler-p)
  ;; DESTRUCTURING-BIND here belongs to the driver. The original target
  ;; lambda list is retained for the target compiler in the load action.
  (let ((whole (gensym)) (env (gensym)) (bindings nil)
        (pattern (copy-list lambda-list)))
    (when (eq (first pattern) '&whole)
      (pop pattern)
      (push (list (pop pattern) whole) bindings))
    (let ((tail (member '&environment pattern)))
      (when tail
        (unless (and (second tail) (symbolp (second tail)))
          (error "Missing &environment binding"))
        (push (list (second tail) env) bindings)
        (setf pattern (append (ldiff pattern tail) (cddr tail)))))
    `(lambda (,whole ,env)
       (let ,bindings
         (destructuring-bind ,pattern
             ,(if compiler-p
                  `(if (eq (car ,whole) ',(standard-name s "FUNCALL"))
                       (cddr ,whole) (cdr ,whole))
                  `(cdr ,whole))
           ,@body)))))

(defun build-expander (s lambda-list body compiler-p)
  (let ((form (expander-lambda s lambda-list body compiler-p)))
    (compile-helper s (second form) (cddr form))))

(defun call-name (s form)
  (cond ((not (consp form)) nil)
        ((eq (car form) (standard-name s "FUNCALL"))
         (let ((fn (second form)))
           (when (and (consp fn) (eq (car fn) 'function))
             (second fn))))
        ((symbolp (car form)) (car form))))

(defun record-action (s form)
  (let ((index (vector-push-extend form (session-actions s))))
    (when (session-on-action s)
      (funcall (session-on-action s) form (1+ index)))))

(defun install-definition (s form now loadp)
  (destructuring-bind (op name &rest tail) form
    (let ((base (if (and (consp name) (eq (car name) (standard-name s "SETF"))
                         (= 2 (length name))) (second name) name)))
      (unless (and (symbolp base) (symbol-package base)
                   (or (and (eq op (standard-name s "DEFMACRO"))
                            (member name (session-seed-definitions s)))
                       (not (member (symbol-home (session-world s) base)
                                    '("COMMON-LISP" "KEYWORD") :test #'equal))))
        (error "Invalid bootstrap definition name ~S" name)))
    (cond
      ((eq op (standard-name s "DEFCONSTANT"))
       (let ((value (funcall (compile-helper s nil (list (first tail))))))
         (literal-graph (session-world s) value)
         (multiple-value-bind (old present) (gethash name (session-constants s))
           (when (and present (not (eql old value)))
             (error "Incompatible redefinition of ~S" name)))
         (setf (gethash name (session-constants s)) value)))
      ((eq op (standard-name s "DEFUN"))
       (when loadp (setf (gethash name (session-functions s)) t))
       (when now
         (setf (gethash name (session-helpers s))
               (compile-helper s (first tail) (rest tail)))))
      (t
       (let* ((compiler-p (eq op (standard-name s "DEFINE-COMPILER-MACRO")))
              (table (cond (compiler-p (session-compiler-macros s))
                           ((eq op (standard-name s "DEFMACRO")) (session-macros s))
                           ((eq op (standard-name s "DEFTYPE")) (session-types s))
                           (t (error "Unsupported bootstrap definition ~A" (if (symbolp op) (symbol-name op) op))))))
         (setf (gethash name table)
               (build-expander s (first tail) (rest tail) compiler-p)))))
    (when loadp (record-action s form))))

(defun process-top-forms (s forms mode loadp env)
  ;; A DECLAIM in a top-level PROGN or EVAL-WHEN is visible to its
  ;; following siblings, even before control returns to PROCESS-SOURCE.
  (let ((global (eq env (session-root s))))
    (dolist (form forms)
      (process-top-level s form mode loadp (if global (session-root s) env)))))

(defun process-top-level (s input &optional mode (loadp t) (env (session-root s)))
  (let* ((*source-form* (if (and *source-offsets* (gethash input *source-offsets*))
                            input *source-form*))
         (*source-environment* env)
         (form (expand-for-core input env :compiler-macros nil))
         (op (car form)) (w (session-world s)))
    (cond
      ((eq op 'progn)
       (process-top-forms s (cdr form) mode loadp env))
      ((scope-operator-p s op)
       (multiple-value-bind (inner body) (scope-body env form)
         (loop while (and (consp (first body)) (eq (caar body) 'declare)) do (pop body))
         (process-top-forms s body mode loadp inner)))
      ((eq op (standard-name s "EVAL-WHEN"))
       (let* ((situations (second form))
              (now (or (and loadp (member :compile-toplevel situations))
                       (and mode (member :execute situations))))
              (later (and loadp (member :load-toplevel situations))))
         (when (or now later)
           (process-top-forms s (cddr form) now later env))))
      ((eq op (cltl2-name s "DEFINE-DECLARATION"))
       (destructuring-bind (operator name args &rest body) form
         (declare (ignore operator))
         (setf (gethash name (session-declarations s)) (compile-helper s args body))
         (when loadp (record-action s form))))
      ((eq op (standard-name s "DECLAIM"))
       (setf (session-root s) (apply-declarations (session-root s) (cdr form)))
       (when loadp (record-action s form)))
      ((eq op (standard-name s "DEFPACKAGE"))
       (let ((options (cddr form)))
         (dolist (option options)
           (unless (member (car option) '(:use :export :nicknames :shadow))
             (error "Unsupported package option ~S" option)))
         (flet ((names (key)
                  (loop for (option . symbols) in options when (eq key option)
                        append (mapcar #'string symbols))))
           (define-package w (string (second form)) :use (names :use)
                           :shadows (names :shadow) :exports (names :export) :nicknames (names :nicknames))))
       (when loadp (record-action s form)))
      ((eq op (standard-name s "IN-PACKAGE"))
       (select-package w (string (second form)))
       (when loadp (record-action s form)))
      (t (install-definition s form mode loadp)))))

(defun process-source (s stream)
  (loop with end = (gensym)
        for form = (progn (when *source-offsets* (clrhash *source-offsets*))
                          (read-target (session-world s) stream nil end))
        until (eq form end) do (process-top-level s form))
  s)
