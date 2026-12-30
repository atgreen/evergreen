;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defstruct (scheme-env (:constructor scheme-env (globals syntax)))
  globals syntax (imports (make-hash-table :test 'eq)))
(defvar *interaction*)
(defvar *libraries*)

;; Each procedure has a home library. Names outside these satellite
;; libraries belong to (scheme base).
(defparameter *procedure-libraries*
  '(("inexact" "acos" "asin" "atan" "cos" "exp" "finite?" "infinite?" "log" "nan?" "sin" "sqrt" "tan")
    ("complex" "make-rectangular" "make-polar" "real-part" "imag-part" "magnitude" "angle")
    ("lazy" "force" "make-promise" "promise?")
    ("eval" "eval" "environment")
    ("load" "load")
    ("repl" "interaction-environment")
    ("time" "current-jiffy" "current-second" "jiffies-per-second")
    ("file" "delete-file" "file-exists?" "open-input-file" "open-output-file"
            "open-binary-input-file" "open-binary-output-file"
            "call-with-input-file" "call-with-output-file"
            "with-input-from-file" "with-output-to-file")
    ("process-context" "command-line" "exit" "emergency-exit" "get-environment-variable"
                       "get-environment-variables")
    ("read" "read")
    ("write" "display" "write" "write-shared" "write-simple")
    ("r5rs" "null-environment" "scheme-report-environment")
    ("char" "char-alphabetic?" "char-lower-case?" "char-upper-case?" "char-whitespace?"
            "char-numeric?" "digit-value" "char-upcase" "char-downcase" "char-foldcase"
            "string-upcase" "string-downcase" "string-foldcase")))

(defun procedure-library (symbol)
  (let ((name (symbol-name symbol)))
    (cond ((member name *cxr-names* :test #'equal) "cxr")
          ((or (eql 0 (search "char-ci" name)) (eql 0 (search "string-ci" name))) "char")
          (t (or (loop for (lib . names) in *procedure-libraries*
                       when (member name names :test #'equal) return lib)
                 "base")))))

(defparameter *primitive-syntax*
  '("and" "begin" "case-lambda" "cond" "cond-expand" "define" "define-record-type" "define-syntax"
    "define-values" "delay" "delay-force" "guard" "if" "include" "include-ci" "lambda" "let" "let*"
    "let-syntax" "letrec" "letrec*" "letrec-syntax" "or" "parameterize" "quasiquote"
    "quote" "set!" "syntax-rules" "unquote" "unquote-splicing" "else" "=>"))

(defun syntax-library (name)
  (cond ((equal name "case-lambda") "case-lambda")
        ((member name '("delay" "delay-force") :test #'equal) "lazy")
        (t "base")))

(defun retain-library-bindings (globals frame)
  ;; Macro templates resolve in this frame even when the importing
  ;; program excludes or shadows the library's procedures. A fresh
  ;; symbol holds its cell without publishing another source name.
  (maphash (lambda (name cell)
             (let ((private (make-symbol (symbol-name name))))
               (setf (get private 'library-cell) cell
                     (gethash name frame) private)))
           globals))

(defun standard-libraries ()
  (let ((catalog (make-hash-table :test 'equal)))
    (flet ((add (library name binding)
             (push (cons name binding)
                   (gethash (list (identifier "scheme") (identifier library)) catalog))))
      (let ((globals (initial-globals)))
        (retain-library-bindings globals *standard-definitions*)
        (maphash (lambda (name cell) (add (procedure-library name) name cell)) globals))
      (dolist (word *primitive-syntax*)
        (add (syntax-library word) (identifier word) (identifier word)))
      (maphash (lambda (name transformer) (add "base" name transformer))
               (car *standard-syntax*)))
    (setf (gethash (list (identifier "evergreen") (identifier "diagnostics")) catalog)
          (diagnostics-library))
    catalog))

(defun resolve-import (spec catalog)
  (unless (and (consp spec) (list-length spec)) (error "expected a library name"))
  (let ((op (car spec)) (args (cddr spec)))
    (cond
      ((member op (list (identifier "only") (identifier "except")))
       (let ((original (resolve-import (second spec) catalog)))
         (dolist (name args)
           (unless (assoc name original) (error "missing library export ~A" name)))
         (loop for pair in original
               when (if (eq op (identifier "only")) (member (car pair) args)
                        (not (member (car pair) args))) collect pair)))
      ((eq op (identifier "prefix"))
       (unless (and (= 1 (length args)) (name-p (first args))) (error "expected a prefix"))
       (loop for (name . binding) in (resolve-import (second spec) catalog)
             collect (cons (identifier (concatenate 'string (symbol-name (first args))
                                                    (symbol-name name))) binding)))
      ((eq op (identifier "rename"))
       (let ((original (resolve-import (second spec) catalog)))
         (dolist (entry args)
           (unless (and (= 2 (length entry)) (assoc (car entry) original) (name-p (second entry)))
             (error "invalid library rename")))
         (loop for (name . binding) in original
               collect (cons (or (second (assoc name args)) name) binding))))
      (t (library-exports spec catalog)))))

(defun empty-environment ()
  (let ((syntax (scope nil)))
    (dolist (word *primitive-syntax*) (setf (gethash (identifier word) (car syntax)) :unavailable))
    (scheme-env (make-hash-table :test 'eq) syntax)))

(defun import-bindings (env exports)
  (let ((globals (scheme-env-globals env)) (frame (first (scheme-env-syntax env))))
    (loop for (name . binding) in exports do
      (setf (gethash name (scheme-env-imports env)) binding)
      (if (consp binding)
          (setf (gethash name globals) binding (gethash name frame) name)
          (setf (gethash name frame) binding))))
  env)

(defun import-sets (env specs catalog)
  ;; Check the whole request before publishing any new binding.
  (let ((seen (make-hash-table :test 'eq)) (exports nil))
    (dolist (spec specs)
      (loop for pair in (resolve-import spec catalog)
            for prior = (or (gethash (car pair) seen)
                            (gethash (car pair) (scheme-env-imports env)))
            do (when (and prior (not (eq prior (cdr pair))))
                 (error "conflicting imports for ~A" (car pair)))
               (setf (gethash (car pair) seen) (cdr pair))
               (push pair exports)))
    (import-bindings env exports)))

(defun scheme-environment (&rest specs)
  (import-sets (empty-environment) specs *libraries*))

(defun report-environment (version &optional syntax-only)
  (unless (eql version 5) (error "expected report version 5"))
  (scheme-env (if syntax-only (make-hash-table :test 'eq) (initial-globals))
              (scope *standard-syntax*)))

(defun eval-source (datum)
  (let ((active (make-hash-table :test 'eq)))
    (labels ((walk (x)
               (make-syntax :location "<eval>:1:1"
                            :value (cond ((consp x) (pairs x))
                                         ((simple-vector-p x)
                                          (when (gethash x active) (error "cyclic vector in eval"))
                                          (setf (gethash x active) t)
                                          (prog1 (map 'simple-vector #'walk x)
                                            (remhash x active)))
                                         (t x))))
             (pairs (xs)
               (when (gethash xs active) (error "cyclic expression in eval"))
               (setf (gethash xs active) t)
               (prog1 (cons (walk (car xs))
                            (let ((tail (cdr xs)))
                              (cond ((null tail) nil) ((consp tail) (pairs tail)) (t (walk tail)))))
                 (remhash xs active))))
      (walk datum))))

(defun compile-in-environment (form env)
  ;; Compile against the selected cells. Tail-call the resulting procedure
  ;; on the caller's continuation so exceptions and call/cc cross eval.
  (let* ((*globals* (scheme-env-globals env))
         (*syntax-environment* (scheme-env-syntax env))
         (*imported-bindings* (scheme-env-imports env))
         (*immutable-environment* (not (eq env *interaction*)))
         (*core-name* 'scheme)
         (node (expand-program-form form)))
    (tail-call (compile-body 0 (lambda () (expression node nil))))))

(defun scheme-eval (datum env)
  (compile-in-environment (eval-source datum) env))

(defun load-reader (source)
  ;; Read only after the preceding form runs. Cache each step so a saved
  ;; continuation always sees the same next form, read error or EOF.
  (let ((ready nil) (step nil))
    (lambda ()
      (unless ready
        (setf step (handler-case
                       (let ((node (read-form source)))
                         (when node (cons node (load-reader source))))
                     (error (condition)
                       (scheme-error (princ-to-string condition) nil :read)))
              ready t))
      step)))

(defun load-next (reader env)
  (let ((step (funcall reader)))
    (cond ((null step) +unspecified+)
          ((scheme-error-p step) (signal-exception step nil))
          (t (push-next (lambda (ignored)
                          (declare (ignore ignored))
                          (load-next (cdr step) env)))
             (compile-in-environment (car step) env)))))

(defun scheme-load (name &optional (env *interaction*))
  (require-string name)
  (unless (scheme-env-p env) (error "expected an environment"))
  ;; Close the file before transferring control to Scheme, which may
  ;; escape and return much later. Only the source text travels with it.
  (let ((source
          (handler-case
              (with-open-file (in name)
                (make-source :name name :paths (list (namestring (truename name)))
                             :stream (make-string-input-stream
                                      (with-output-to-string (out)
                                        (loop for ch = (read-char in nil nil)
                                              while ch do (write-char ch out))))))
            (error (condition)
              (return-from scheme-load
                (signal-exception (scheme-error (princ-to-string condition) (list name) :file) nil))))))
    (load-next (load-reader source) env)))

(defun environment-procedures (bind)
  (funcall bind "environment" #'scheme-environment)
  (funcall bind "eval" #'scheme-eval)
  (funcall bind "load" #'scheme-load)
  (funcall bind "interaction-environment" (lambda () *interaction*))
  (funcall bind "scheme-report-environment" #'report-environment)
  (funcall bind "null-environment" (lambda (version) (report-environment version t))))
