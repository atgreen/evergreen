;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Target lexical overlays. Never ask the bootstrap host to resolve a
;;; target name. Copies share the unchanged tails of their association lists.
(in-package #:egcl.xc)

(defun checked-environment (s env)
  (let ((e (or env (session-root s))))
    (unless (and (environment-p e)
                 (eq (session-expansion-owner s) (session-expansion-owner (environment-session e)))
                 (or (null (environment-extent e)) (car (environment-extent e))))
      (error "Foreign or expired expansion environment"))
    e))

(defun invoke-expander (fn form env)
  (let* ((view (copy-environment env)) (extent (list t)))
    (setf (environment-extent view) extent)
    (unwind-protect (funcall fn form view)
      (setf (car extent) nil))))

(defun variable-entry (env name)
  (assoc name (environment-variables env)))

(defun globally-special-p (s name)
  (or (member name (session-io-specials s))
      (and (symbolp name) (equal (symbol-name name) "*PINNED-BLOCKING-ACTION*")
           (eq (symbol-package name) (lookup-package (session-world s) "EGCL-FIBER")))
      (and (symbolp name) (equal (symbol-name name) "*INIT-HOOKS*")
           (eq (symbol-package name) (lookup-package (session-world s) "EGCL-EXT")))
      (eq name (standard-name s "*FEATURES*"))
      (eq name (standard-name s "*GENSYM-COUNTER*"))
      (eq name (standard-name s "*DEFAULT-PATHNAME-DEFAULTS*"))
      (eq name (standard-name s "*PACKAGE*"))
      (eq (second (variable-entry (session-root s) name)) :special)))

(defun note-undefined-variable (s name)
  ;; A free reference to a variable never proclaimed special. It still
  ;; reads or writes the global value, but the standard expects a WARNING,
  ;; as SBCL gives, so COMPILE and COMPILE-FILE report it. Note each name
  ;; once per top-level form.
  (unless (or (member name *noted-undefined-variables* :test #'eq)
              ;; A global value in the running image, such as a constant
              ;; that compile-time code defined below top level (iterate's
              ;; DEFCONST), is defined, as SBCL sees it.
              #+egcl (and (world-resident (session-world s)) (symbolp name) (boundp name)))
    (push name *noted-undefined-variables*)
    ;; Inside a compilation unit, defer it to the unit's end, as SBCL does.
    (let ((unit #+egcl (let ((var (find-symbol "*COMPILATION-UNIT*" "EGCL")))
                         (and var (boundp var) (symbol-value var)))
                #-egcl nil))
      (if (consp unit)
          (push name (car unit))
          (warn "undefined variable: ~S" name)))))

(defun bind-variable (env name kind &optional expansion)
  (when (globally-special-p (environment-session env) name)
    (when (eq kind :symbol-macro) (error 'program-error))
    (setf kind :special))
  (when (known-constant-p (environment-session env) name)
    (if (eq kind :symbol-macro)
        (error 'program-error)
        (error "Cannot bind constant ~S" name)))
  (let ((next (copy-environment env)))
    (when (assoc name (environment-integer-assertions next))
      (push (list name) (environment-integer-assertions next)))
    (push (list name kind expansion nil t) (environment-variables next))
    next))

(defun declaration-specs (body)
  (loop for form in body while (and (consp form) (eq (car form) 'declare))
        append (cdr form)))

(defun apply-declarations (env specs)
  (let ((next (copy-environment env)))
    (dolist (spec specs)
      (case (car spec)
        ((inline notinline)
         (dolist (name (cdr spec))
           (push (cons name (car spec)) (environment-inlining next))
           (if (eq 'notinline (car spec))
               (pushnew name (environment-notinline next) :test #'equal)
               (setf (environment-notinline next)
                     (remove name (environment-notinline next) :test #'equal)))))
        ((type special)
         (dolist (name (if (eq (car spec) 'type) (cddr spec) (cdr spec)))
           (let* ((prior (variable-entry next name))
                  (kind (if (eq (car spec) 'special) :special (second prior)))
                  (facts (fourth prior)))
             (when (and (eq kind :special) (eq (second prior) :symbol-macro))
               (error 'program-error))
             (when (eq (car spec) 'type)
               (setf facts (acons 'type (second spec) (remove 'type facts :key #'car))))
             (push (list name kind (third prior) facts (fifth prior)) (environment-variables next)))))
        (otherwise (record-declaration next spec))))
    next))

(defvar *local-lambda* (make-symbol "LOCAL-LAMBDA"))
(defvar *method-scope* (make-symbol "METHOD-SCOPE"))
(defvar *function-scope* (make-symbol "FUNCTION-SCOPE"))

(defun local-function-form (s form)
  ;; FLET initializes in the outer scope. LABELS first binds all homes
  ;; so lifted lambdas can capture cells shared by mutual references.
  (destructuring-bind (op definitions &rest body) form
    (let ((recursive (eq op (standard-name s "LABELS")))
          (names nil) (bindings nil) (stores nil))
      (loop for (name args . forms) in definitions do
        (let* ((base (if (consp name) (second name) name))
               (home (gensym "LOCAL"))
               (fn (list* *local-lambda* home base args forms)))
          ;; Constants can name functions. A malformed SETF name must
          ;; still be distinguished from the valid name (SETF NIL).
          (unless (and (symbolp base)
                       (or (symbolp name)
                           (and (consp name) (eq (car name) (standard-name s "SETF"))
                                (= (length name) 2)))
                       (not (assoc name names :test #'equal)))
            (error "Invalid or duplicate local function name ~S" name))
          (push (list name home) names)
          (push (list home (unless recursive fn)) bindings)
          (when recursive (push (list (standard-name s "SETF") home fn) stores))))
      `(let ,(nreverse bindings)
         (,*function-scope* ,names ,@(nreverse stores) (locally ,@body))))))

(defun scope-operator-p (s op)
  (or (eq op *method-scope*) (eq op *function-scope*) (eq op 'locally) (eq op (standard-name s "MACROLET"))
      (eq op (standard-name s "SYMBOL-MACROLET"))))

(defun scope-body (env form)
  (let ((s (environment-session env)) (next (copy-environment env))
        (body (cdr form)) (seen nil))
    (when (eq (car form) *method-scope*)
      (return-from scope-body (values (method-environment s (second form) env) (cddr form))))
    (when (eq (car form) *function-scope*)
      (dolist (binding (pop body))
        (push binding (environment-local-functions next))
        (push (car binding) (environment-shadowed next))
        (setf (environment-macros next)
              (remove (car binding) (environment-macros next) :key #'car)))
      (return-from scope-body (values next body)))
    (unless (eq (car form) 'locally)
      (dolist (binding (pop body))
        (let ((name (first binding)))
          (unless (and (symbolp name) (not (member name seen)))
            (error "Invalid local macro name ~S" name))
          (push name seen)
          (if (eq (car form) (standard-name s "MACROLET"))
              (destructuring-bind (name args &rest forms) binding
                (setf (environment-local-functions next)
                      (remove name (environment-local-functions next) :key #'car))
                (push (cons name (let ((memo *expander-memo*))
                                   (multiple-value-bind (known found) (if memo (gethash binding memo) (values nil nil))
                                     (cond (found known)
                                           (memo (setf (gethash binding memo)
                                                       (build-expander s args forms nil env name)))
                                           (t (build-expander s args forms nil env name))))))
                      (environment-macros next)))
              (destructuring-bind (name expansion) binding
                (when (or (globally-special-p s name)
                          (eq :special (second (variable-entry env name))))
                  (error 'program-error))
                (setf next (bind-variable next name :symbol-macro expansion)))))))
    (values (apply-declarations next (declaration-specs body)) body)))

(defun compiler-expander (name env)
  (unless (or (member name (environment-notinline env) :test #'equal)
              (member name (environment-shadowed env) :test #'equal)
              (assoc name (environment-macros env)))
    (gethash name (session-compiler-macros (environment-session env)))))

(defun intrinsic-expander (s name)
  ;; Operators lowered directly by the front end still have two-argument
  ;; macro functions. Use a private operator for forms that require that
  ;; lowering, so MACROEXPAND terminates and the result remains executable.
  (when (and (intrinsic-macro-p name (world-cl-package (session-world s)))
             (not (member (symbol-name name)
                          '("CALL-METHOD" "PPRINT-POP" "PPRINT-EXIT-IF-LIST-EXHAUSTED"
                            "LOOP-FINISH") :test #'equal)))
    (lambda (form environment)
      (let ((env (checked-environment s environment))
            (source (cons name (cdr form))))
        (cond ((eq name (standard-name s "LAMBDA")) (list 'function source))
              ((eq name (standard-name s "MULTIPLE-VALUE-LIST"))
               (list (standard-name s "MULTIPLE-VALUE-CALL")
                     (list 'function (standard-name s "LIST")) (second source)))
              ((eq name (standard-name s "SETF"))
               (let ((next (expand-assignment s source env)))
                 (if (eq next source) (cons '%intrinsic source) next)))
              (t (cons '%intrinsic source)))))))

(defun public-expansion-step (form env)
  (let* ((s (environment-session env))
         (name (and (consp form) (car form)))
         (fn (and (symbolp name) name
                  (not (assoc name (environment-macros env)))
                  (not (member name (environment-shadowed env)))
                  (not (gethash name (session-macros s)))
                  (intrinsic-expander s name))))
    (if fn (values (invoke-expander fn form env) t name)
        (expansion-step form env nil))))

;;; What an expander can learn from ENV: the local macros, the lexical
;;; variables and symbol macros, the local functions and the declarations.
(defun expansion-view (env)
  (list (environment-macros env) (environment-variables env)
        (environment-local-functions env) (environment-shadowed env)
        (environment-notinline env) (environment-user-declarations env)
        (environment-policy env)))

(defun same-view-p (a b)
  (flet ((same-list-p (xs ys test)
           (loop (cond ((eq xs ys) (return t))
                       ((or (atom xs) (atom ys)) (return nil))
                       ((funcall test (car xs) (car ys)) (pop xs) (pop ys))
                       (t (return nil))))))
    (destructuring-bind (macros variables functions &rest rest) a
      (destructuring-bind (other-macros other-variables other-functions &rest other-rest) b
        (and (same-list-p macros other-macros
                          (lambda (x y) (and (eq (car x) (car y)) (eq (cdr x) (cdr y)))))
             (same-list-p variables other-variables #'equal)
             (same-list-p functions other-functions
                          (lambda (x y) (if (and (consp x) (consp y)) (eq (car x) (car y)) (eq x y))))
             (equal rest other-rest))))))

(defun expansion-step (form env compiler-macros)
  (let* ((s (environment-session env))
         (name (call-name s form))
         (variable (and (symbolp form) (variable-entry env form)))
         (macro (and (consp form) (eq name (car form))
                     (or (cdr (assoc name (environment-macros env)))
                         (and (not (member name (environment-shadowed env) :test #'equal))
                              (gethash name (session-macros s))))))
         (compiler (and compiler-macros name (not macro) (compiler-expander name env))))
    (cond ((eq (second variable) :symbol-macro) (values (third variable) t form))
          ((and name (eq name (standard-name s "SETF")) (eq name (car form)))
           (let ((next (expand-assignment s form env)))
             (values next (not (eq form next)) name)))
          ;; In test position OR need only report success. Preserve the
          ;; ordinary expansion for local macros and all value contexts.
          ((and macro (eq compiler-macros :predicate) (eq name 'or)
                (not (assoc name (environment-macros env)))
                (consp (cdr form)) (consp (cddr form)))
           (values `(if ,(second form) t (or ,@(cddr form))) t name))
          ;; A global macro's expansion of FORM is shared with an earlier
          ;; expansion of it for the same form as read (*EXPANSION-MEMO*).
          ((and macro *expansion-memo* (not (assoc name (environment-macros env))))
           ;; One form can appear in two places, and an expander can
           ;; look at its environment, so an expansion is shared only
           ;; where the expander would see the same things.
           (let* ((view (expansion-view env))
                  (known (assoc view (gethash form *expansion-memo*) :test #'same-view-p)))
             (if known
                 (values (cdr known) t name)
                 (let ((next (invoke-expander macro form env)))
                   (push (cons view next) (gethash form *expansion-memo*))
                   (values next t name)))))
          (macro (values (invoke-expander macro form env) t name))
          (compiler
           (let ((next (invoke-expander compiler form env)))
             (values next (not (eq form next)) name)))
          (t (values form nil nil)))))

(defun direct-local-call (s form env named)
  ;; A single call immediately inside the definition scope needs no
  ;; closure or captured cells. Never substitute source at a different
  ;; lexical depth or expand a macro twice to discover references.
  (when (and (consp (second form)) (null (cdr (second form)))
             (consp (first (second form))) (consp (third form))
             (or (null (cdddr form)) (and (eq (car (third form)) 'declare)
                                          (consp (fourth form)) (null (cddddr form)))))
    (let* ((binding (first (second form))) (name (first binding))
           (call (or (fourth form) (third form))) (init (second binding))
           (fn (if named binding
                   (if (and (consp init) (eq (car init) 'function) (= 2 (length init)))
                       (second init) init))))
      (when (and (symbolp name) name (not (keywordp name)) (not (eq name t))
                 (or (null (fourth form))
                     (equal (third form)
                            (list 'declare (list 'dynamic-extent
                                                 (if named (list 'function name) name)))))
                 (if named
                     (and (eq name (car call))
                          (not (member name (environment-notinline env))))
                     (and (= 2 (length binding)) (consp fn) (eq 'lambda (car fn))
                          (not (globally-special-p s name))
                          (not (eq :special (second (variable-entry env name))))
                          (eq (car call) (standard-name s "FUNCALL"))
                          (not (assoc (car call) (environment-local-functions env)))
                          (not (assoc (car call) (environment-macros env)))
                          (not (member (car call) (environment-notinline env)))
                          (eq (second call) name))))
        (let ((args (second fn)) (actuals (if named (cdr call) (cddr call))))
          (when (and (cdr fn) (listp args) (= (length args) (length actuals))
                     (= (length args) (length (remove-duplicates args)))
                     (every (lambda (x) (and (symbolp x) (not (member x lambda-list-keywords)))) args)
                     ;; No argument can take a reference to the removed binding.
                     (every (lambda (x)
                              (and (atom x) (or named (not (eq x name)))
                                   (not (eq :symbol-macro (second (variable-entry env x))))))
                            actuals))
            (list* 'let (mapcar #'list args actuals)
                   (if named (named-function-body name (cddr fn) (standard-name s "BLOCK"))
                       (definition-body (cddr fn))))))))))

(defun local-tail-value-p (s env definitions x)
  ;; Inspect only binding-free syntax. An unknown expander could capture
  ;; a local function or its parameters, even without a visible reference.
  (cond ((atom x) (not (eq :symbol-macro (second (variable-entry env x)))))
        ((eq (car x) 'quote) t)
        (t
         (let ((op (car x)))
           (and (symbolp op) (not (assoc op definitions))
                (or (member op '(if progn setq))
                    (and (member (symbol-name op)
                                 '("+" "-" "*" "/" "1+" "1-" "ZEROP" "=" "/=" "<" ">" "<=" ">="
                                   "EQ" "EQL" "NOT" "NULL" "ATOM" "CONS" "CAR" "CDR" "LIST"
                                   "LOGAND" "LOGIOR" "LOGXOR" "ASH" "AREF" "LENGTH" "VALUES"
                                   "PLUSP" "MINUSP" "ODDP" "EVENP" "CONSP" "LISTP" "ENDP"
                                   "SYMBOLP" "CADR" "CDDR" "FIRST" "REST" "SECOND"
                                   "MOD" "REM" "MIN" "MAX" "ABS" "EQUAL" "SVREF" "CHAR" "SCHAR")
                                 :test #'string=)
                         (eq op (standard-name s (symbol-name op)))
                         (not (assoc op (environment-macros env)))
                         (not (gethash op (session-macros s)))
                         ;; The built-in =, /= and ZEROP transforms bind only
                         ;; fresh temporaries and evaluate each operand once.
                         ;; Keep rejecting unknown expanders that may capture
                         ;; locals.
                         (let ((expander (compiler-expander op env)))
                           (or (null expander)
                               (eq expander #'transform-binary-comparison)
                               (eq expander #'transform-zerop)))))
                (loop for arg in (cdr x) always (local-tail-value-p s env definitions arg)))))))

(defun local-tail-transfer (s env targets exit form)
  ;; Every branch either returns to the same block or transfers to a
  ;; local entry. NIL declines the entire group, including dead branches.
  (let ((target (and (consp form) (assoc (car form) targets))))
    (cond (target
           (let ((slots (cddr target)) (args (cdr form)))
             (when (and (= (length args) (length slots))
                        (loop for arg in args always (local-tail-value-p s env targets arg)))
               `(progn
                  ,@(loop for slot in slots for arg in args collect (list 'setq slot arg))
                  (,(standard-name s "GO") ,(second target))))))
          ((and (consp form) (eq (car form) 'if))
           (when (and (member (length form) '(3 4))
                      (local-tail-value-p s env targets (second form)))
             (let ((yes (local-tail-transfer s env targets exit (third form)))
                   (no (local-tail-transfer s env targets exit (fourth form))))
               (when (and yes no) (list 'if (second form) yes no)))))
          ((local-tail-value-p s env targets form)
           (list (standard-name s "RETURN-FROM") exit form)))))

(defun local-tail-group (s form env)
  ;; One entry and one continuation for the entire LABELS group. Each
  ;; transfer writes private slots in evaluation order. Rebind parameters
  ;; only at the destination, so swaps and mutual calls see the old values.
  (let ((defs (second form)) (entry (third form)) (exit (gensym)) (targets nil)
        (slots nil) (blocks nil))
    (unless (and (null (cdddr form)) (consp entry) (assoc (car entry) defs))
      (return-from local-tail-group nil))
    (dolist (def defs)
      (let ((name (first def)) (args (second def)))
        (unless (and (symbolp name) name (not (keywordp name)) (not (eq name t))
                     (not (assoc name targets)) (not (member name (environment-notinline env)))
                     (consp (cddr def)) (listp args)
                     (= (length args) (length (remove-duplicates args)))
                     (loop for arg in args always
                       (and (symbolp arg) arg (not (eq arg t)) (not (keywordp arg))
                            (not (member arg lambda-list-keywords))
                            (not (globally-special-p s arg))
                            (not (eq :special (second (variable-entry env arg)))))))
          (return-from local-tail-group nil))
        (let ((homes (loop repeat (length args) collect (gensym))))
          (push (list* name (gensym) homes) targets)
          (setf slots (append homes slots)))))
    (let ((start (local-tail-transfer s env targets exit entry)))
      (unless start (return-from local-tail-group nil))
      (dolist (def defs)
        (let* ((target (assoc (first def) targets))
               (forms (cddr def))
               (decls nil))
          ;; Re-establish parameter types on every transfer, inside
          ;; the destination LET. Other declarations can change binding
          ;; or expansion semantics and still require the full closure.
          (loop while (and (consp (car forms)) (eq (caar forms) 'declare)) do
            (dolist (spec (cdar forms))
              (unless (and (consp spec) (eq (car spec) 'type)
                           (consp (cdr spec))
                           (loop for var in (cddr spec) always (member var (second def))))
                (return-from local-tail-group nil)))
            (push (pop forms) decls))
          (unless (and forms (null (cdr forms))) (return-from local-tail-group nil))
          (let ((body (local-tail-transfer s env targets exit (car forms))))
            (unless body (return-from local-tail-group nil))
            (push (second target) blocks)
            (push `(let ,(mapcar #'list (second def) (cddr target))
                     ,@(nreverse decls) ,body) blocks))))
      `(,(standard-name s "BLOCK") ,exit
         (let ,slots
           (,(standard-name s "TAGBODY") ,start ,@(nreverse blocks)))))))

(defun self-tail-definition (s form)
  ;; A resident DEFUN whose body calls the function itself only in tail
  ;; position, with arguments LOCAL-TAIL-GROUP can move, loops instead of
  ;; growing the stack (CLHS 3.2.2.3 lets a self call be local). The body
  ;; becomes the entry of a one-function group; the DEFUN keeps its name,
  ;; lambda list and implicit block. Anything else is left unchanged.
  (or (and (world-resident (session-world s))
           (eq (car form) (standard-name s "DEFUN"))
           (consp (cdr form)) (consp (cddr form))
           (let ((name (second form)) (args (third form)) (body (cdddr form))
                 (doc nil) (decls nil))
             (and (symbolp name) name (listp args)
                  (every (lambda (arg) (and (symbolp arg) (not (member arg lambda-list-keywords))))
                         args)
                  (progn
                    (loop (cond ((and (stringp (car body)) (cdr body) (not doc))
                                 (setf doc (list (pop body))))
                                ((and (consp (car body)) (eq (caar body) 'declare))
                                 (push (pop body) decls))
                                (t (return))))
                    (setf decls (nreverse decls))
                    (and body (null (cdr body)) (self-call-p name (car body))))
                  (let ((group (local-tail-group
                                s `(labels ((,name ,args ,@decls ,(tail-if-form s (car body))))
                                     (,name ,@args))
                                (session-root s))))
                    (and group `(,(car form) ,name ,args ,@doc ,@decls ,group))))))
      (general-self-tail-definition s form)
      form))

(defun general-self-tail-definition (s form)
  ;; The general case: required and &OPTIONAL parameters, and self calls
  ;; in tail position through IF, COND, CASE, WHEN, UNLESS, PROGN, BLOCK
  ;; and LET or LET* of lexical variables. Each tail self call assigns
  ;; the argument slots and jumps to the top, where fresh parameter
  ;; bindings run the &OPTIONAL defaults again, so closures still capture
  ;; one binding per call. Other self calls stay ordinary calls.
  (when (and (world-resident (session-world s))
             (eq (car form) (standard-name s "DEFUN"))
             (consp (cdr form)) (consp (cddr form)) (listp (cdddr form)))
    (let ((name (second form)) (lambda-list (third form)) (body (cdddr form))
          (doc nil) (decls nil) (required nil) (optional nil) (state :required))
      (unless (and (symbolp name) name (listp lambda-list)) (return-from general-self-tail-definition nil))
      (dolist (item lambda-list)
        (cond ((and (eq item '&optional) (eq state :required)) (setf state :optional))
              ((and (symbolp item) item (not (member item lambda-list-keywords)) (eq state :required))
               (push item required))
              ((and (eq state :optional) (symbolp item) item (not (member item lambda-list-keywords)))
               (push (list item nil nil) optional))
              ((and (eq state :optional) (consp item) (symbolp (car item)) (car item)
                    (listp (cdr item)) (<= (length item) 3)
                    (or (null (cddr item)) (and (symbolp (third item)) (third item))))
               (push (list (first item) (second item) (third item)) optional))
              (t (return-from general-self-tail-definition nil))))
      (setf required (nreverse required) optional (nreverse optional))
      (loop (cond ((and (stringp (car body)) (cdr body) (not doc)) (setf doc (list (pop body))))
                  ((and (consp (car body)) (eq (caar body) 'declare)) (push (pop body) decls))
                  (t (return))))
      (setf decls (nreverse decls))
      (let ((params (append required (mapcar #'first optional)
                            (remove nil (mapcar #'third optional)))))
        (unless (and body (self-call-p name body)
                     (= (length params) (length (remove-duplicates params)))
                     (notany (lambda (p) (or (globally-special-p s p) (known-constant-p s p) (keywordp p) (eq p t))) params)
                     (not (tail-declarations-block-p s decls params name)))
          (return-from general-self-tail-definition nil)))
      (let* ((slots (loop repeat (+ (length required) (length optional)) collect (gensym "ARG")))
             (flags (loop repeat (length optional) collect (gensym "SUPPLIED")))
             (outer-flags (loop repeat (length optional) collect (gensym "SUPPLIED")))
             (top (gensym "TOP")) (exit (gensym "EXIT")) (found nil))
        (labels ((op-p (x names)
                   (and (consp x) (symbolp (car x))
                        (some (lambda (n) (or (eq (car x) (standard-name s n))
                                              (and (string= n "PROGN") (eq (car x) 'progn))
                                              (and (string= n "IF") (eq (car x) 'if))
                                              (and (string= n "LET") (eq (car x) 'let))
                                              (and (string= n "LET*") (eq (car x) 'let*))))
                              names)))
                 (last-form (forms)
                   ;; Rewrite the last of FORMS, a body.
                   (if (consp forms)
                       (append (butlast forms) (list (walk (car (last forms)))))
                       forms))
                 (transfer (args)
                   (setf found t)
                   `(progn
                      (,(standard-name s "PSETQ")
                       ,@(loop for slot in slots for arg in args append (list slot arg)))
                      ,@(loop for flag in flags for i from (length required)
                              collect (list 'setq flag (if (< i (length args)) t nil)))
                      (,(standard-name s "GO") ,top)))
                 (walk (x)
                   (cond
                     ((atom x) x)
                     ((and (eq (car x) name) (listp (cdr x))
                           (<= (length required) (length (cdr x)) (length slots)))
                      (transfer (cdr x)))
                     ((op-p x '("IF"))
                      (if (<= 3 (length x) 4)
                          `(,(car x) ,(second x) ,(walk (third x)) ,@(when (cdddr x) (list (walk (fourth x)))))
                          x))
                     ((op-p x '("PROGN")) (cons (car x) (last-form (cdr x))))
                     ((op-p x '("BLOCK"))
                      (if (and (consp (cdr x)) (symbolp (second x)))
                          (list* (car x) (second x) (last-form (cddr x)))
                          x))
                     ((op-p x '("WHEN" "UNLESS"))
                      (if (consp (cdr x)) (list* (car x) (second x) (last-form (cddr x))) x))
                     ((op-p x '("COND"))
                      (cons (car x)
                            (loop for clause in (cdr x)
                                  collect (if (and (consp clause) (consp (cdr clause)))
                                              (cons (car clause) (last-form (cdr clause)))
                                              clause))))
                     ((op-p x '("CASE" "ECASE" "TYPECASE" "ETYPECASE"))
                      (if (consp (cdr x))
                          (list* (car x) (second x)
                                 (loop for clause in (cddr x)
                                       collect (if (and (consp clause) (consp (cdr clause)))
                                                   (cons (car clause) (last-form (cdr clause)))
                                                   clause)))
                          x))
                     ((op-p x '("LET" "LET*"))
                      ;; Only lexical bindings: a tail call must leave a
                      ;; special binding in force.
                      (if (and (consp (cdr x)) (listp (second x))
                               (loop for b in (second x)
                                     always (let ((v (if (consp b) (car b) b)))
                                              (and (symbolp v) (not (globally-special-p s v)))))
                               (not (some (lambda (f) (and (consp f) (eq (car f) 'declare)
                                                           (some (lambda (spec)
                                                                   (and (consp spec)
                                                                        (member (car spec) '(special notinline))))
                                                                 (cdr f))))
                                          (cddr x))))
                          (list* (car x) (second x) (last-form (cddr x)))
                          x))
                     (t x))))
          (let ((new-body (last-form body)))
            (unless found (return-from general-self-tail-definition nil))
            `(,(car form) ,name
              (,@required ,@(when optional '(&optional))
               ,@(loop for flag in outer-flags for (var) in optional collect (list var nil flag)))
              ,@doc
              (let (,@(loop for slot in slots for var in (append required (mapcar #'first optional))
                            collect (list slot var))
                    ,@(mapcar #'list flags outer-flags))
                (,(standard-name s "BLOCK") ,exit
                 (,(standard-name s "TAGBODY")
                  ,top
                  (,(standard-name s "RETURN-FROM") ,exit
                   (let* (,@(loop for slot in slots for var in required collect (list var slot))
                          ,@(loop for (var default supplied) in optional
                                  for slot in (nthcdr (length required) slots)
                                  for flag in flags
                                  collect (list var `(if ,flag ,slot ,default))
                                  when supplied collect (list supplied flag)))
                     ,@decls
                     ,@new-body))))))))))))

(defun tail-declarations-block-p (s decls params name)
  ;; Declarations that change what a parameter or the self call means.
  (declare (ignore s))
  (some (lambda (decl)
          (some (lambda (spec)
                  (and (consp spec)
                       (or (and (eq (car spec) 'special) (intersection (cdr spec) params))
                           (and (eq (car spec) 'notinline) (member name (cdr spec))))))
                (cdr decl)))
        decls))

(defun self-call-p (name form)
  ;; FORM contains a call of NAME outside quoted data.
  (and (consp form) (not (eq (car form) 'quote))
       (or (eq (car form) name)
           (loop for tail = form then (cdr tail) while (consp tail)
                 thereis (self-call-p name (car tail))))))

(defun tail-if-form (s form)
  ;; Rewrite COND, WHEN, UNLESS and single-form PROGN in tail position as
  ;; IF, the only branch LOCAL-TAIL-TRANSFER follows. Other forms stay.
  (flet ((is (name) (and (consp form) (eq (car form) (standard-name s name)))))
    (cond ((atom form) form)
          ((and (eq (car form) 'if) (<= 3 (length form) 4))
           `(if ,(second form) ,(tail-if-form s (third form)) ,(tail-if-form s (fourth form))))
          ((and (member (car form) (list 'progn (standard-name s "PROGN"))) (= (length form) 2))
           (tail-if-form s (second form)))
          ((and (or (is "WHEN") (is "UNLESS")) (= (length form) 3))
           (let ((branch (tail-if-form s (third form))))
             (if (is "WHEN") `(if ,(second form) ,branch nil) `(if ,(second form) nil ,branch))))
          ((and (is "COND")
                (every (lambda (clause) (and (consp clause) (consp (cdr clause)) (null (cddr clause))))
                       (cdr form)))
           (labels ((clauses (rows)
                      (if (null rows) nil
                          (destructuring-bind (test value) (car rows)
                            (if (and (eq test t) (null (cdr rows)))
                                (tail-if-form s value)
                                `(if ,test ,(tail-if-form s value) ,(clauses (cdr rows))))))))
             (clauses (cdr form))))
          (t form))))

(defun install-symbol-macro (s name expansion)
  (unless (and (symbolp name) (not (known-constant-p s name))
               (not (globally-special-p s name)))
    (error 'program-error))
  (setf (session-root s) (bind-variable (session-root s) name :symbol-macro expansion))
  name)

(defun symbol-macro-definition (s form)
  (destructuring-bind (op name expansion) form
    (declare (ignore op))
    `(,(intern "%PUBLISH-SYMBOL-MACRO" (world-package-library (session-world s)))
      ',name ',expansion)))

(defun lock-guarded-definition (s name definition)
  ;; A nested definition of a locked name is an error when reached,
  ;; unless WITHOUT-PACKAGE-LOCKS has bound the flag by then.
  (if (locked-name-p s name)
      `(,(standard-name s "PROGN")
        (,(standard-name s "UNLESS")
         (,(standard-name s "SYMBOL-VALUE")
          ',(target-symbol (session-world s) "EGCL-EXT" "*IGNORE-PACKAGE-LOCKS*"))
         ,(package-lock-violation-form s name "Defining"))
        ,definition)
      definition))

(defun lower-local-call (s form env)
  (let ((op (car form)) (functions (environment-local-functions env)))
    (cond ((eq op (standard-name s "DEFINE-SYMBOL-MACRO"))
           (symbol-macro-definition s form))
          ((and (eq op (standard-name s "DEFMACRO"))
                (world-package-library (session-world s)))
           ;; Capture the lexical environment, but publish the expander
           ;; only if control actually reaches this definition.
           (destructuring-bind (operator name parameters &rest body) form
             (declare (ignore operator))
             (lock-guarded-definition
              s name
              `(,(intern "%PUBLISH-MACRO" (world-package-library (session-world s)))
                ',name (function ,(expander-lambda s parameters body nil name))))))
          ((and (eq op (standard-name s "DEFUN"))
                (world-package-library (session-world s)))
           ;; Top-level definitions have their own compile/load protocol.
           ;; Here only executing this expression installs the global binding.
           (destructuring-bind (operator name parameters &rest body) form
             (declare (ignore operator))
             (check-target-function-name s name)
             ;; Portable code defines a standard function only if it is
             ;; missing, so the violation is an error only when reached.
             (let* ((pkg (world-package-library (session-world s)))
                    (doc (nth-value 1 (definition-body body)))
                    (fn `(function (lambda ,parameters
                                     ,@(named-function-body name body (standard-name s "BLOCK")))))
                    ;; A standard function's binding is the resident one
                    ;; that (SETF FDEFINITION) writes, which calls read.
                    (publish (if (locked-name-p s name)
                                 `(,(standard-name s "PROGN")
                                   (,(standard-name s "SETF") (,(standard-name s "FDEFINITION") ',name) ,fn)
                                   ',name)
                                 `(,(intern "%PUBLISH-FUNCTION" pkg) ',name ,fn))))
               (lock-guarded-definition
                s name
                (if doc
                    `(progn ,publish (,(intern "%STORE-DOCUMENTATION" pkg) ',name 'function ,doc) ',name)
                    publish)))))
          ((or (eq op (standard-name s "LABELS")) (eq op (standard-name s "FLET")))
           ;; As in SBCL, the form compiles to an error when it binds a
           ;; COMMON-LISP function name (CLHS 11.1.2.1.2 item 2). Also as
           ;; in SBCL, a symbol with no function, macro or special operator
           ;; definition may be bound, with its SETF name: trivia's
           ;; optimizer has a local function TYPE.
           (when (and (consp (cdr form)) (listp (second form)))
             (dolist (binding (second form))
               (when (and (consp binding) (locked-name-p s (car binding))
                          (let ((name (car binding)))
                            (fboundp (if (consp name) (second name) name))))
                 (return-from lower-local-call
                   (package-lock-violation-form s (car binding) "Binding as a local function")))))
           (or (and (or (eq op (standard-name s "FLET"))
                        ;; A single nonrecursive LABELS binding needs
                        ;; neither the entry transfer nor parameter slots.
                        (and (consp (second form)) (null (cdr (second form)))
                             (consp (first (second form)))
                             (every (lambda (x) (local-tail-value-p s env (second form) x))
                                    (cddr (first (second form))))))
                    (direct-local-call s form env t))
               (and (eq op (standard-name s "LABELS")) (local-tail-group s form env))
               (local-function-form s form)))
          ((eq op 'let)
           (let ((binding (car (second form))))
             (or (and (consp binding) (consp (second binding))
                      (member (car (second binding)) '(lambda function))
                      (direct-local-call s form env nil))
                 form)))
          ;; Use the existing checked arithmetic and overflow paths.
          ;; Leave locally bound operators to the closure lowering below.
          ((and (or (eq op (standard-name s "1+")) (eq op (standard-name s "1-")))
                (consp (cdr form)) (null (cddr form))
                (not (member op (environment-notinline env)))
                (not (member op (environment-shadowed env)))
                (not (assoc op functions)))
           (list (if (eq op (standard-name s "1+")) '+ '-) (second form) 1))
          ;; Malformed calls still evaluate the supplied arguments and
          ;; signal in the dynamic context of the call.
          ((and (not (assoc op functions))
                (or (and (eq op (standard-name s "FUNCALL")) (null (cdr form)))
                    (and (eq op (standard-name s "APPLY")) (null (cddr form)))
                    (and (eq op (standard-name s "FUNCALL"))
                         (equal (second form) (list 'function (standard-name s "APPLY")))
                         (not (assoc (standard-name s "APPLY") functions))
                         (null (cdddr form)))))
           `(progn ,@(cdr form) (,(standard-name s "ERROR") ',(standard-name s "PROGRAM-ERROR"))))
          ((null functions) form)
          ((eq op 'function)
           (or (second (assoc (second form) functions :test #'equal)) form))
          ((and (eq op (standard-name s "SETF")) (consp (second form)))
           (let* ((place (second form))
                  (writer (second (assoc (list op (car place)) functions :test #'equal))))
             (if writer
                 ;; Evaluate place operands once before the new value.
                 (destructuring-bind (set dst value) form
                   (declare (ignore set dst))
                   (let ((temps (loop for arg in (cdr place) collect (gensym "PLACE"))))
                     `(let ,(mapcar #'list temps (cdr place))
                        (,(standard-name s "FUNCALL") ,writer ,value ,@temps))))
                 form)))
          (t
           (let* ((name (call-name s form))
                  ;; CALL-NAME also returns NIL for computed operators.
                  (slot (and (or name (null op)
                                 (and (eq op (standard-name s "FUNCALL"))
                                      (equal (second form) '(function nil))))
                             (second (assoc name functions :test #'equal)))))
             (if slot
                 (let ((call (standard-name s "FUNCALL")))
                   (list* call slot (if (eq op call) (cddr form) (cdr form))))
                 form))))))

;;; A macro may return objects it built, such as CFFI's parsed foreign
;;; types. Compile each instance in an evaluated position, bare or quoted,
;;; as the LOAD-TIME-VALUE of its MAKE-LOAD-FORM, with any init form run
;;; on the new object. Instances inside other quoted data stay literal,
;;; and the literal checks reject them. Only resident code can meet
;;; instances, and only expansions that fail the plain-literal walk need
;;; the rewrite.
;;; One LOAD-TIME-VALUE form per object and COMPILE-FILE run. Expanding
;;; the same form shares its cell (EXPAND-LOAD-TIME-VALUE), so every
;;; reference in a file loads as the same object (CLHS 3.2.4.4). A file
;;; is compiled in several sessions, so the run is the file's truename,
;;; a fresh pathname for each COMPILE-FILE; elsewhere, the session.
(defvar *externalized-objects* nil)

(defun externalized-objects (s)
  (let ((run (or *compile-file-truename* s)))
    (unless (eq (car *externalized-objects*) run)
      (setf *externalized-objects* (cons run (make-hash-table :test 'eq))))
    (cdr *externalized-objects*)))

;;; Replace each object in FORM that has a MAKE-LOAD-FORM method with
;;; forms that make it at load time. A macro call keeps its arguments:
;;; the macro may use an object itself, and whatever it puts in its own
;;; expansion is replaced then. With SHALLOW, only FORM itself is
;;; replaced, when it is such a constant.
(defun externalize-instances (s form &optional env shallow)
  #-egcl (declare (ignore s env shallow))
  #-egcl form
  #+egcl
  (if (or (and shallow (or (symbolp form) (and (consp form) (not (eq (car form) 'quote)))))
          (plain-expansion-p (session-world s) form))
      form
      (let ((quote (standard-name s "QUOTE")) (seen (make-hash-table :test #'eq))
            ;; Instances whose load forms are being built, innermost first.
            (building nil) (memo (externalized-objects s)))
        (labels ((instancep (x)
                   ;; Anything the literal graph cannot hold may have a
                   ;; MAKE-LOAD-FORM method.
                   (not (or (consp x) (symbolp x) (numberp x) (characterp x)
                            (arrayp x) (hash-table-p x) (pathnamep x) (packagep x) (functionp x))))
                 (creation (x)
                   ;; A form that makes X at load time, and whether X has a
                   ;; method. Without one, keep the object for the literal
                   ;; checks to report.
                   (let ((entry (assoc x building)))
                     (when entry
                       ;; X's initializer is building this object: it may
                       ;; refer to X by its variable (CLHS 3.2.4.4). Each
                       ;; object built since then depends on that variable.
                       ;; A cycle through creation forms alone is an error.
                       (unless (second entry)
                         (error "~S refers to itself through MAKE-LOAD-FORM creation forms" x))
                       (loop for e in building until (eq e entry) do (setf (third e) t))
                       (return-from creation (values (second entry) t))))
                   (let ((known (gethash x memo)))
                     (when known (return-from creation (values known t))))
                   (multiple-value-bind (create init)
                       ;; COMPILE-FILE may hold the methods in a session
                       ;; helper that is not yet the global function.
                       (handler-case (funcall (target-fdefinition s (standard-name s "MAKE-LOAD-FORM")) x)
                         (error () (return-from creation (values x nil))))
                     ;; (OBJECT VARIABLE CAPTURED): the variable once the
                     ;; initializer runs; whether an outer object's is used.
                     (let ((object (gensym "OBJECT")) (entry (list x nil nil)))
                       (push entry building)
                       ;; The forms may hold other instances, such as slot
                       ;; values MAKE-LOAD-FORM-SAVING-SLOTS quotes.
                       (unwind-protect
                            (let* ((make (walk create))
                                   (make (if init
                                             (progn
                                               (setf (second entry) object)
                                               `(,(standard-name s "LET") ((,object ,make))
                                                 ;; The initializer may quote the object,
                                                 ;; as MAKE-LOAD-FORM-SAVING-SLOTS does.
                                                 ,(walk (subst object x (subst object (list quote x) init :test #'equal)))
                                                 ,object))
                                             make)))
                              (if (third entry)
                                  ;; Built in place, inside the object it refers to.
                                  (values make t)
                                  (values (setf (gethash x memo)
                                                (list (standard-name s "LOAD-TIME-VALUE") make))
                                          t)))
                         (setf building (remove entry building))))))
                 (once (form)
                   ;; A constant holding instances is built once. Inside an
                   ;; instance's load forms, its forms already run once.
                   (if building form (list (standard-name s "LOAD-TIME-VALUE") form)))
                 (load-form (x)
                   (multiple-value-bind (make found) (creation x)
                     (if found make x)))
                 (nested-p (x)
                   ;; Whether a constant holds an instance in a cons, a
                   ;; simple vector or a hash table. Lists run along CDRs.
                   (let ((visited (make-hash-table :test #'eq)) (pending (list x)))
                     (loop while pending do
                       (let ((y (pop pending)))
                         (loop
                           (cond ((instancep y) (return-from nested-p t))
                                 ((gethash y visited) (return))
                                 ((consp y) (setf (gethash y visited) t)
                                  (push (car y) pending) (setf y (cdr y)))
                                 ((simple-vector-p y) (setf (gethash y visited) t)
                                  (loop for e across y do (push e pending)) (return))
                                 ((hash-table-p y) (setf (gethash y visited) t)
                                  (maphash (lambda (k v) (push k pending) (push v pending)) y)
                                  (return))
                                 (t (return))))))
                     nil))
                 (build (x)
                   ;; A form that rebuilds the constant X at load time, each
                   ;; instance from its MAKE-LOAD-FORM forms.
                   (cond ((instancep x)
                          (multiple-value-bind (make found) (creation x)
                            (if found make (list quote x))))
                         ((not (nested-p x)) (list quote x))
                         ((consp x)
                          (list (standard-name s "CONS") (build (car x)) (build (cdr x))))
                         ((simple-vector-p x)
                          (cons (standard-name s "VECTOR") (map 'list #'build x)))
                         ((hash-table-p x)
                          (let* ((table (gensym "TABLE"))
                                 (test (hash-table-test x))
                                 (test (if (member (symbol-name test) '("EQ" "EQL" "EQUAL" "EQUALP")
                                                   :test #'string=)
                                           (standard-name s (symbol-name test))
                                           test)))
                            `(,(standard-name s "LET")
                              ((,table (,(standard-name s "MAKE-HASH-TABLE")
                                        ,(target-symbol (session-world s) "KEYWORD" "TEST")
                                        (,quote ,test))))
                              ,@(loop for k being the hash-keys of x using (hash-value v)
                                      collect `(,(standard-name s "SETF")
                                                (,(standard-name s "GETHASH") ,(build k) ,table)
                                                ,(build v)))
                              ,table)))
                         (t (list quote x))))
                 (macro-call-p (x)
                   ;; As EXPANSION-STEP finds a macro in ENV.
                   (let ((name (car x)))
                     (and env (symbolp name)
                          (or (assoc name (environment-macros env))
                              (and (not (member name (environment-shadowed env) :test #'equal))
                                   (gethash name (session-macros s)))))))
                 (walk (x)
                   (cond ((instancep x) (load-form x))
                         ;; A table or vector evaluates to itself, so a
                         ;; macro may insert one unquoted.
                         ((and (or (hash-table-p x) (simple-vector-p x)) (nested-p x))
                          (once (build x)))
                         ((atom x) x)
                         ((gethash x seen) x)
                         ((and (eq (car x) quote) (consp (cdr x)) (instancep (cadr x)))
                          (let ((form (load-form (cadr x))))
                            (if (eq form (cadr x)) x form)))
                         ;; A quoted constant holding instances is rebuilt
                         ;; once, at load time.
                         ((and (eq (car x) quote) (consp (cdr x)) (nested-p (cadr x)))
                          (once (build (cadr x))))
                         ((eq (car x) quote) x)
                         ;; Inside an object's own load forms, walk everything.
                         ((and (not building) (or shallow (macro-call-p x))) x)
                         ;; A symbol macro's expansion is code only where the
                         ;; symbol is used, and that use is an expansion step.
                         ;; A macro may also fetch it with MACROEXPAND.
                         ((and (not building) (eq (car x) (standard-name s "SYMBOL-MACROLET"))
                               (consp (cdr x)))
                          (let ((body (walk (cddr x))))
                            (if (eq body (cddr x)) x (list* (car x) (cadr x) body))))
                         (t (setf (gethash x seen) t)
                            (let ((head (walk (car x))) (tail (walk (cdr x))))
                              (if (and (eq head (car x)) (eq tail (cdr x)))
                                  x
                                  (cons head tail)))))))
          (walk form)))))

(defun live-literal-session-p (s)
  (and (world-resident (session-world s)) (session-function-publisher s)))

(defun redefined-standard-function-p (s name env)
  ;; A COMMON-LISP function redefined in the running image, which no
  ;; local function shadows here (%PUBLISH-FUNCTION records them).
  #-egcl (declare (ignore s name env))
  #+egcl
  (let ((w (session-world s)))
    (and (world-resident w) (symbolp name) (symbol-package name)
         (equal (ignore-errors (symbol-home w name)) "COMMON-LISP")
         (not (member name (environment-shadowed env) :test #'equal))
         (funcall (egcl-prim::library-helper "%STANDARD-REDEFINED-P") name))))

(defun expand-for-core (form env &key (compiler-macros t) public)
  (let ((s (environment-session env)) (origins nil))
    (checked-environment s env)
    (loop repeat 128 do
      (when (and (not public) (consp form) (eq (car form) '%intrinsic))
        (return (values (cdr form) (nreverse origins))))
      ;; Call a redefined standard function through its symbol, so the
      ;; library's own definition is not linked in its place.
      (when (and (not public) (consp form))
        (cond ((redefined-standard-function-p s (car form) env)
               ;; Not (FUNCALL 'F ...): the front end calls a quoted name directly.
               (setf form `(,(standard-name s "FUNCALL")
                            (,(standard-name s "SYMBOL-FUNCTION") (quote ,(car form)))
                            ,@(cdr form))))
              ((and (eq (car form) (standard-name s "FUNCTION")) (consp (cdr form))
                    (null (cddr form)) (redefined-standard-function-p s (second form) env))
               (setf form `(,(standard-name s "SYMBOL-FUNCTION") (quote ,(second form)))))
              ;; The front end calls (FUNCALL #'F ...) by name, before it
              ;; expands #'F, so replace #'F here too.
              ((and (member (car form) (list (standard-name s "FUNCALL") (standard-name s "APPLY")
                                             (standard-name s "MULTIPLE-VALUE-CALL")))
                    (consp (cdr form)) (consp (second form))
                    (eq (car (second form)) (standard-name s "FUNCTION"))
                    (consp (cdr (second form))) (null (cddr (second form)))
                    (redefined-standard-function-p s (second (second form)) env))
               (setf form `(,(car form)
                            (,(standard-name s "SYMBOL-FUNCTION") (quote ,(second (second form))))
                            ,@(cddr form))))))
      (multiple-value-bind (next changed name)
          (if public (public-expansion-step form env) (expansion-step form env compiler-macros))
        (unless changed
          ;; A constant an earlier expansion left in a macro's arguments
          ;; reaches here once the compiler evaluates it. Its
          ;; LOAD-TIME-VALUE form expands in turn.
          (let ((constant (if (or public (live-literal-session-p s))
                              form
                              (externalize-instances s form env t))))
            (when (eq constant form)
              (when (and compiler-macros (consp form))
                (setf form (lower-local-call s form env)))
              (return (values form (nreverse origins))))
            (setf next constant)))
        ;; Live EVAL can retain arbitrary Lisp objects by identity. Only
        ;; cross compilation and file output require portable literals.
        ;; Objects left in macro arguments are checked once replaced.
        ;; MACROEXPAND returns the expansion itself, as MACROEXPAND-1 does.
        (unless (or public (live-literal-session-p s))
          (setf next (externalize-instances s next env))
          (unless (load-form-tree-p next)
            (validate-expansion (session-world s) next)))
        (when name (push name origins))
        (setf form next))
      finally (error "Expansion cycle through ~S" origins))))

;; Private operator identity prevents collisions with reader-created names.
(defvar *primitive-loop* (make-symbol "PRIMITIVE-LOOP"))
(defvar *fixnum-test* (make-symbol "FIXNUM-TEST"))

(defun expand-derived-type (s spec env)
  ;; DEFTYPE expanders receive the whole specifier, including the name.
  ;; Bound chains of aliases. Common built-in types allocate no argument list.
  (dotimes (i 128)
    (let ((fn (gethash (if (consp spec) (car spec) spec) (session-types s))))
      (unless fn (return-from expand-derived-type spec))
      (setf spec (invoke-expander fn (if (consp spec) spec (list spec)) env))))
  (error "Too many nested type expansions for ~S" spec))

(defun target-fixnum-interval (s spec)
  ;; Only replace tests whose entire denotation fits the target tag.
  ;; Unbounded INTEGER and larger byte widths may include bignums.
  (let ((low (gethash (standard-name s "MOST-NEGATIVE-FIXNUM") (session-constants s)))
        (high (gethash (standard-name s "MOST-POSITIVE-FIXNUM") (session-constants s))))
    (flet ((endpoint (bound step)
             (cond ((integerp bound) bound)
                   ((and (consp bound) (null (cdr bound)) (integerp (car bound)))
                    (+ (car bound) step)))))
      (cond ((eq spec 'fixnum) (list low high))
            ;; An explicit FIXNUM conjunct bounds even an open-ended
            ;; INTEGER range. Every other conjunct must be accounted
            ;; for because the resulting test replaces the whole type.
            ((and (consp spec) (eq (car spec) 'and) (member 'fixnum (cdr spec)))
             (let ((a low) (b high))
               (dolist (part (cdr spec))
                 (unless (eq part 'fixnum)
                   (unless (and (consp part) (eq (first part) 'integer)
                                (consp (cdr part)) (consp (cddr part)) (null (cdddr part)))
                     (return-from target-fixnum-interval nil))
                   (let ((left (if (eq (second part) '*) low (endpoint (second part) 1)))
                         (right (if (eq (third part) '*) high (endpoint (third part) -1))))
                     (unless (and left right) (return-from target-fixnum-interval nil))
                     (setf a (max a left) b (min b right)))))
               (when (<= a b) (list a b))))
            ((and (consp spec) (eq (car spec) 'integer)
                  (consp (cdr spec)) (consp (cddr spec)) (null (cdddr spec)))
             (let ((a (endpoint (second spec) 1)) (b (endpoint (third spec) -1)))
               (when (and a b (<= low a b high)) (list a b))))
            ((and (consp spec) (consp (cdr spec)) (null (cddr spec))
                  (integerp (second spec)))
             (let ((n (second spec)))
               (when (and (eq (first spec) (standard-name s "MOD"))
                          (plusp n) (<= (1- n) high))
                 (return-from target-fixnum-interval (list 0 (1- n))))
               (case (first spec)
                 ;; The positive power of two just beyond HIGH is a
                 ;; bignum. Use the target endpoints at full width.
                 (unsigned-byte (when (<= 0 n (integer-length high))
                                  (list 0 (if (= n (integer-length high))
                                              high (1- (ash 1 n))))))
                 (signed-byte (when (<= 1 n (1+ (integer-length high)))
                                (if (= n (1+ (integer-length high)))
                                    (list low high)
                                    (let ((half (ash 1 (1- n))))
                                      (list (- half) (1- half)))))))))))))

(defun integer-range-form (s spec value host)
  ;; Unbounded INTEGER types can admit bignums. Keep these calls out
  ;; of the fixnum-only rewrite and preserve open endpoint semantics.
  (let ((numbers (world-number-package (session-world s))))
    (when (and (or numbers host)
               (or (eq spec 'integer)
                   (and (consp spec) (eq (first spec) 'integer)
                        (typep (rest spec) '(or null (cons t null) (cons t (cons t null)))))))
      (destructuring-bind (&optional (low '*) (high '*)) (and (consp spec) (cdr spec))
        (flet ((endpoint (x)
                 (cond ((eq x '*) nil)
                       ((typep x '(signed-byte 63)) x)
                       ((typep x '(cons (signed-byte 63) null)) (car x))
                       (t (return-from integer-range-form nil)))))
          (let ((a (endpoint low)) (b (endpoint high)))
            (if host
                `(typep ,value ',spec)
                `(,(intern "%INTEGER-RANGE" numbers) ,value
                  ,a ,(consp low) ,b ,(consp high)))))))))

(defvar *tag-test* (make-symbol "TAG-TEST"))

;; Match target symbols by identity, including the imported syntax names.
(defparameter *tag-predicates*
  '(("LIST" "LISTP" :list) ("CONS" "CONSP" :cons) ("ATOM" "ATOM" :atom)
    ("FUNCTION" "FUNCTIONP" :function)
    ("NULL" "NULL" :null) ("SYMBOL" "SYMBOLP" :symbol)
    ("CHARACTER" "CHARACTERP" :character) ("STRING" "STRINGP" :string)
    ("SIMPLE-STRING" "SIMPLE-STRING-P" :simple-string)
    ("BASE-STRING" "STRINGP" :string)
    ("SIMPLE-BASE-STRING" "SIMPLE-STRING-P" :simple-string)
    ("BIT-VECTOR" "BIT-VECTOR-P" :bit-vector)
    ("SIMPLE-BIT-VECTOR" "SIMPLE-BIT-VECTOR-P" :simple-bit-vector)
    ("SIMPLE-VECTOR" "SIMPLE-VECTOR-P" :simple-vector)))

(defun tag-kind (s name column)
  (when (symbolp name)
    (let ((entry (find (symbol-name name) *tag-predicates* :key column :test #'string=)))
      (when (and entry (eq name (standard-name s (funcall column entry))))
        (third entry)))))

(defvar *instance-field* (make-symbol "INSTANCE-FIELD"))
(defvar *structure-reader* (make-symbol "STRUCTURE-READER"))
(defvar *structure-test* (make-symbol "STRUCTURE-TEST"))

(defun install-private-reader (s w name definition)
  ;; Only the image builder owns these private DEFSTRUCT definitions.
  ;; Keep the functions for indirect calls and leave writers linked.
  ;; COMPILER-EXPANDER handles NOTINLINE and lexical shadowing.
  (when (and (symbol-package name)
             (eq (symbol-package name) (world-current w))
             (member (symbol-package name)
                     (list (world-input-package w) (world-stream-package w)))
             (member (car (fourth definition)) '(%structure-ref %structure-p)))
    (let ((reader (second definition))
          (prefix (if (eq (car (fourth definition)) '%structure-p)
                      (list *structure-test* name)
                      (list *structure-reader* name (third (fourth definition))))))
      (setf (gethash reader (session-compiler-macros s))
            (lambda (call environment)
              (declare (ignore environment))
              (if (and (eq (car call) reader) (= 2 (length call)))
                  (append prefix (cdr call))
                  call))))))

(defun octet-vector-type-p (s spec)
  (equal spec (list (standard-name s "VECTOR") '(unsigned-byte 8))))

(defun user-code-p (s)
  ;; The current package is public and not the compiler's: the private
  ;; libraries and the compiler use rank-one arrays only.
  (let* ((w (session-world s)) (pkg (world-current w))
         (home (and pkg (gethash pkg (world-names w)))))
    (and home (eq pkg (gethash home (world-packages w))) (not (equal home "EGCL.XC")))))

(defun type-test-form (s spec object &key host env)
  ;; Return NIL to decline the entire rewrite, even for a nested type.
  ;; Host helpers operate on target syntax and session-local definitions.
  (labels ((decline () (return-from type-test-form nil))
           (named (name) (standard-name s name))
           (host-predicate (name value)
             ;; Shared tag predicates have compatible host representations.
             ;; Resolve user predicates at expansion execution time, never
             ;; through the host symbol's global function definition.
             (cond ((tag-kind s name #'second)
                    (list (find-symbol (symbol-name name) :cl) value))
                   ((eq name (named "ODDP")) `(oddp ,value))
                   ((eq name (named "EVENP")) `(evenp ,value))
                   (t `(funcall (gethash ',name ',(session-helpers s)) ,value))))
           (array-test (spec value)
             ;; EGCL currently represents rank-one arrays. VECTOR specifies
             ;; a size directly, ARRAY specifies a rank or a dimension list.
             (let* ((parts (if (consp spec) spec (list spec)))
                    (simple (eq (car parts) (named "SIMPLE-ARRAY")))
                    (element (if (cdr parts)
                                 (expand-derived-type s (second parts) (or env (session-root s)))
                                 '*))
                    (shape (if (cddr parts) (third parts) '*))
                    (size (cond ((eq (car parts) (named "VECTOR")) shape)
                                ;; User code may hold arrays of any rank,
                                ;; which the run-time test recognizes.
                                ((and (eq shape '*) (not host) (user-code-p s)) (decline))
                                ((or (eq shape '*) (eql shape 1)) '*)
                                ((and (consp shape) (null (cdr shape))) (first shape))
                                (t (decline))))
                    (key (gensym)))
               (when (or (cdddr parts)
                         (not (or (eq size '*) (typep size '(integer 0 4294967293)))))
                 (decline))
               (let* ((storage
                        (cond ((eq element '*) (test (named "VECTOR") key))
                              ((eq element t)
                               (if simple (test 'simple-vector key)
                                   `(and ,(test (named "VECTOR") key)
                                         (eq (,(if host 'array-element-type (named "ARRAY-ELEMENT-TYPE")) ,key) t))))
                              ((member element (list (named "CHARACTER") (named "BASE-CHAR")
                                                     (named "STANDARD-CHAR") (named "EXTENDED-CHAR")))
                               `(and ,(test (named (if simple "SIMPLE-STRING" "STRING")) key)
                                     (eq (,(if host 'array-element-type (named "ARRAY-ELEMENT-TYPE")) ,key)
                                         ',(if host (upgraded-array-element-type (find-symbol (symbol-name element) :cl))
                                               (if (member element (list (named "BASE-CHAR") (named "STANDARD-CHAR")))
                                                   (named "BASE-CHAR") (named "CHARACTER"))))))
                              ((or (eq element (named "BIT")) (equal element '(unsigned-byte 1)))
                               (test (named (if simple "SIMPLE-BIT-VECTOR" "BIT-VECTOR")) key))
                              ((eq element (named "DOUBLE-FLOAT"))
                               (if host `(typep ,key '(vector double-float))
                                   (list *tag-test* key :double-vector)))
                              ((equal element '(unsigned-byte 16))
                               (if host `(typep ,key '(vector (unsigned-byte 16)))
                                   (list *tag-test* key :u16-vector)))
                              ((equal element '(signed-byte 16))
                               (if host `(typep ,key '(vector (signed-byte 16)))
                                   (list *tag-test* key :i16-vector)))
                              ((equal element '(unsigned-byte 8))
                               (if host `(typep ,key '(vector (unsigned-byte 8)))
                                   (list *tag-test* key :octet-vector)))
                              (t (decline))))
                      (plain (and simple (or (eq element (named "DOUBLE-FLOAT")) (eq element '*)
                                              (equal element '(signed-byte 16)) (equal element '(unsigned-byte 16)) (equal element '(unsigned-byte 8))))))
                 `(let ((,key ,value))
                    (and ,storage
                         ,@(when plain
                             `((not (,(if host 'adjustable-array-p (named "ADJUSTABLE-ARRAY-P")) ,key))
                               (not (,(if host 'array-has-fill-pointer-p (named "ARRAY-HAS-FILL-POINTER-P")) ,key))
                               (not (,(if host 'array-displacement (named "ARRAY-DISPLACEMENT")) ,key))))
                         ,@(unless (eq size '*)
                             `((eql (,(if host 'array-total-size (named "ARRAY-TOTAL-SIZE")) ,key) ,size))))))))
           (test (type value)
             (setf type (expand-derived-type s type (or env (session-root s))))
             (let ((kind (tag-kind s type #'first))
                   (bounds (target-fixnum-interval s type)))
               (cond
                 ((or (eq type t) (null type)) `(progn ,value ,type))
                 ((member type (list (named "BASE-STRING") (named "SIMPLE-BASE-STRING")))
                  (array-test (list (named (if (eq type (named "BASE-STRING")) "ARRAY" "SIMPLE-ARRAY"))
                                    (named "BASE-CHAR") '(*)) value))
                 ((member type (list (named "BASE-CHAR") (named "STANDARD-CHAR")
                                     (named "EXTENDED-CHAR")))
                  (let ((x (gensym)) (code (gensym)))
                    `(let ((,x ,value))
                       (if ,(test (named "CHARACTER") x)
                           (let ((,code (,(if host 'char-code (named "CHAR-CODE")) ,x)))
                             ,(cond ((eq type (named "STANDARD-CHAR"))
                                     `(if (eql ,code 10) t ,(test '(integer 32 126) code)))
                                    ((eq type (named "BASE-CHAR")) (test '(integer 0 255) code))
                                    (t `(if ,(test '(integer 0 255) code) nil t))))
                           nil))))
                 ((or (member type (list (named "CLASS") (named "STANDARD-CLASS")
                                         (named "BUILT-IN-CLASS") (named "STRUCTURE-CLASS")
                                         (named "STANDARD-OBJECT")))
                      (assoc type (world-class-plans (session-world s))))
                  (list (if host '%class-instance-p (mop-symbol s "%CLASS-INSTANCE-P"))
                        value (list 'quote type)))
                 ;; A logical pathname is a pathname with a named host.
                 ((eq type (named "LOGICAL-PATHNAME"))
                  (if host
                      `(typep ,value 'logical-pathname)
                      (let ((key (gensym)))
                        `(let ((,key ,value))
                           (and (,(named "PATHNAMEP") ,key)
                                (,(named "STRINGP") (,(named "PATHNAME-HOST") ,key)))))))
                 ((member type (list (named "TWO-WAY-STREAM") (named "SYNONYM-STREAM")
                                     (named "CONCATENATED-STREAM") (named "BROADCAST-STREAM")))
                  (let ((name (symbol-name type)))
                    (if host
                        (list 'typep value (list 'quote (find-symbol name "CL")))
                        (list (intern (concatenate 'string "%" name "-P")
                                      (world-package-library (session-world s))) value))))
                 ((eq type (named "STREAM"))
                  (list (named "STREAMP") value))
                 ((eq type (named "READTABLE"))
                  (list (named "READTABLEP") value))
                 ((eq type (named "PATHNAME"))
                  (list (named "PATHNAMEP") value))
                 ((eq type (named "NUMBER"))
                  (test (list 'or (named "REAL") (named "COMPLEX")) value))
                 ((eq type (named "FLOAT"))
                  (test (list 'or (named "SINGLE-FLOAT") (named "DOUBLE-FLOAT")) value))
                 ((eq type (named "RATIONAL"))
                  (test (list 'or 'integer (named "RATIO")) value))
                 ((eq type (named "REAL"))
                  (test (list 'or 'integer (named "RATIO") (named "SINGLE-FLOAT")
                              (named "DOUBLE-FLOAT")) value))
                 ((eq type (named "BOOLEAN"))
                  (test (list (named "MEMBER") t nil) value))
                 ((eq type (named "COMPLEX"))
                  (if host `(complexp ,value) (list *tag-test* value :complex)))
                 ((or (eq type (named "DOUBLE-FLOAT")) (eq type (named "LONG-FLOAT")))
                  (if host `(typep ,value 'double-float) (list *tag-test* value :double-float)))
                 ((or (eq type (named "SINGLE-FLOAT")) (eq type (named "SHORT-FLOAT")))
                  (if host `(typep ,value 'single-float) (list *tag-test* value :single-float)))
                 ((eq type (named "RATIO"))
                  (if host `(typep ,value 'ratio) (list *tag-test* value :ratio)))
                 ((eq type (named "BIGNUM"))
                  (if host `(typep ,value 'bignum) (list *tag-test* value :bignum)))
                 ((eq type (named "KEYWORD")) `(,(named "KEYWORDP") ,value))
                 ((eq type (named "HASH-TABLE"))
                  (list (if host 'hash-table-p (named "HASH-TABLE-P")) value))
                 ((and (not host) (world-condition-package (session-world s))
                       (eq type (named "RESTART")))
                  (list (intern "%RESTART-P" (world-condition-package (session-world s))) value))
                 ((and (world-package-library (session-world s)) (eq type (named "PACKAGE")))
                  `(,(named "PACKAGEP") ,value))
                 ((and (consp type) (eq (car type) 'cons))
                  (let ((key (gensym)) (args (cdr type)))
                    (unless (or (null args)
                                (and (consp args)
                                     (or (null (cdr args))
                                         (and (consp (cdr args)) (null (cddr args))))))
                      (decline))
                    (flet ((part (tail accessor)
                             (if (or (null tail) (member (car tail) '(t *))) t
                                 (test (car tail) (list accessor key)))))
                      `(let ((,key ,value))
                         (if ,(test 'cons key)
                             (if ,(part args 'car) ,(part (cdr args) 'cdr) nil)
                             nil)))))
                 (bounds
                  (if host
                      `(typep ,value '(integer ,@bounds))
                      (list* *fixnum-test* value bounds)))
                 ((and (consp type) (member (car type) (list 'and 'or (named "MEMBER"))))
                  (let ((key (gensym)))
                    `(let ((,key ,value))
                       ,(combine (cdr type) key (car type)))))
                 ((and (consp type) (consp (cdr type)) (null (cddr type))
                       (eq (car type) 'not))
                  `(if ,(test (second type) value) nil t))
                 ((and (consp type) (eq (car type) 'eql)
                       (consp (cdr type)) (null (cddr type)))
                  `(eql ,value ',(second type)))
                 ((and (consp type) (eq (car type) (named "SATISFIES"))
                       (consp (cdr type)) (null (cddr type)) (symbolp (second type)))
                  ;; Use the global predicate, even inside a local function scope.
                  (let ((name (second type)))
                    `(if ,(if host
                              (host-predicate name value)
                              `(,(named "FUNCALL") ',name ,value))
                         t nil)))
                 ((eq type (named "SEQUENCE"))
                  (test (list 'or (named "LIST") (named "VECTOR")) value))
                 ((eq type (named "VECTOR")) (list (if host 'vectorp (named "VECTORP")) value))
                 ((eq type (named "BIT")) (test '(integer 0 1) value))
                 ((and (not host) (equal type (list (named "VECTOR") '(unsigned-byte 16))))
                  (list *tag-test* value :u16-vector))
                 ((and (not host) (equal type (list (named "VECTOR") '(signed-byte 16))))
                  (list *tag-test* value :i16-vector))
                 ((and (not host) (octet-vector-type-p s type)) (list *tag-test* value :octet-vector))
                 ((member (if (consp type) (car type) type)
                          (list (named "ARRAY") (named "SIMPLE-ARRAY") (named "VECTOR")))
                  (array-test type value))
                 ((and (consp type) (member (car type) (list 'simple-vector (named "BIT-VECTOR")
                                                            (named "SIMPLE-BIT-VECTOR")
                                                            (named "STRING") (named "SIMPLE-STRING")
                                                            (named "BASE-STRING") (named "SIMPLE-BASE-STRING")))
                       (or (null (cdr type)) (and (consp (cdr type)) (null (cddr type)))))
                  (let ((size (if (cdr type) (second type) '*)) (key (gensym)))
                    (cond ((eq size '*) (test (car type) value))
                          ((typep size '(integer 0 4294967293))
                           `(let ((,key ,value))
                              (if ,(test (car type) key)
                                  (eql (,(if host 'array-total-size (named "ARRAY-TOTAL-SIZE")) ,key) ,size) nil)))
                          (t (decline)))))
                 ((or (eq type 'unsigned-byte) (equal type '(unsigned-byte))
                      (equal type '(unsigned-byte *)))
                  (test '(integer 0) value))
                 ((or (eq type 'signed-byte) (equal type '(signed-byte))
                      (equal type '(signed-byte *)))
                  (test 'integer value))
                 ;; Wider than the fixnum interval. Check the required
                 ;; bits without constructing a potentially huge bound.
                 ((and (consp type) (member (car type) '(signed-byte unsigned-byte))
                       (consp (cdr type)) (null (cddr type))
                       (integerp (second type))
                       (>= (second type) (if (eq (car type) 'signed-byte) 1 0)))
                  (cond (host `(typep ,value ',type))
                        ((world-number-package (session-world s))
                         `(,(intern "%BYTE-WIDTH-P" (world-number-package (session-world s)))
                           ,value ,(second type) ,(eq (car type) 'signed-byte)))
                        (t (decline))))
                 ((integer-range-form s type value host))
                 (kind
                  (if host
                      (let ((predicate (second (find kind *tag-predicates* :key #'third))))
                        (host-predicate (named predicate) value))
                      (list *tag-test* value kind)))
                 (host (decline))
                 ((or (assoc type (session-compile-conditions s))
                      (assoc type (world-condition-plans (session-world s))))
                  (list (intern "%MATCH" (world-condition-package (session-world s)))
                        value (list 'quote type)))
                 ((gethash type (session-layouts s)) (list *structure-test* type value))
                 (t (decline)))))
           (combine (parts key op)
             (cond ((null parts) (eq op 'and))
                   ((atom parts) (decline))
                   (t (let ((predicate (if (eq op (named "MEMBER"))
                                           `(eql ,key ',(car parts))
                                           (test (car parts) key)))
                            (rest (combine (cdr parts) key op)))
                        (if (eq op 'and)
                            `(if ,predicate ,rest nil)
                            `(if ,predicate t ,rest)))))))
    (test spec object)))

(defun constant-type-test (s args &key host env)
  (when (= 2 (length args))
    (let ((type (second args)))
      (multiple-value-bind (spec known)
          (cond ((and (consp type) (eq 'quote (car type)) (= 2 (length type)))
                 (values (second type) t))
                ((or (eq type t) (null type)) (values type t))
                ((symbolp type) (gethash type (session-constants s))))
        (when known (type-test-form s spec (first args) :host host :env env))))))

(defun transform-typep (form env)
  (let* ((s (environment-session env))
         (args (call-arguments s form)))
    (or (constant-type-test s args :env env) form)))

;;; SLOT-VALUE of a constant slot name: each call site keeps the offset
;;; it last found for an instance's class in a private symbol cell.
(defun transform-slot-value (form env)
  (let* ((s (environment-session env)) (name (third form))
         (mop (world-mop-package (session-world s))))
    (if (and mop (eq (car form) (standard-name s "SLOT-VALUE"))
             (= (length form) 3)
             (consp name) (eq (car name) 'quote) (consp (cdr name)) (null (cddr name))
             (symbolp (second name)))
        (list (intern "%SLOT-VALUE-AT" mop) (second form) name
              (list 'quote (make-symbol "SLOT-OFFSET")))
        form)))

(defvar *format-plan* (make-symbol "FORMAT-PLAN"))

(defun integer-format-plan (control i)
  ;; Constant MINCOL and optional literal PADCHAR. Leave variable
  ;; parameters, grouping and modifiers to the full directive parser.
  (let ((n (length control)) (width 0) (pad #\Space))
    (loop while (and (< i n) (digit-char-p (char control i))) do
      (setf width (+ (* width 10) (digit-char-p (char control i))))
      (unless (typep width 'fixnum) (return-from integer-format-plan nil))
      (incf i))
    (when (and (< (+ i 3) n) (char= (char control i) #\,)
               (char= (char control (1+ i)) #\'))
      (setf pad (char control (+ i 2)))
      (incf i 3))
    (when (< i n)
      (let ((base (case (char control i)
                    ((#\d #\D) 10) ((#\x #\X) 16)
                    ((#\o #\O) 8) ((#\b #\B) 2))))
        (when base (values (list :integer base width pad) i))))))

(defun parse-format-plan (control)
  ;; NIL is a valid empty plan. The second value distinguishes a decline.
  ;; An empty ~{~} takes its body from an argument, which plans cannot.
  (when (search "~{~}" control) (return-from parse-format-plan nil))
  (let ((ops nil) (start 0) (nest nil))
    (flet ((literal (end)
             (when (< start end) (push (subseq control start end) ops))))
      (loop for i from 0 below (length control)
            when (char= #\~ (char control i)) do
              (literal i)
              (when (= (incf i) (length control)) (return-from parse-format-plan nil))
              (push (case (char control i)
                      ((#\a #\A) :a) ((#\s #\S) :s) ((#\d #\D) :d) ((#\f #\F) :f)
                      (#\~ "~") (#\% (string #\Newline)) (#\& :fresh)
                      (#\@ (unless (and (< (incf i) (length control))
                                         (char= #\[ (char control i)))
                             (return-from parse-format-plan nil))
                           (let ((begin (list :optional)))
                             (push begin nest)
                             begin))
                      (#\] (let ((begin (pop nest)))
                             (unless (eq (car begin) :optional) (return-from parse-format-plan nil))
                             (setf (cdr begin) (position begin ops))
                             :end))
                      (#\{ (let ((begin (list :iterate)))
                             (push begin nest)
                             begin))
                      (#\} (let ((begin (pop nest)))
                             (unless (eq (car begin) :iterate) (return-from parse-format-plan nil))
                             (setf (cdr begin) (position begin ops))
                             :repeat))
                      (#\^ :escape)
                      (otherwise
                       (multiple-value-bind (op end) (integer-format-plan control i)
                         (unless op (return-from parse-format-plan nil))
                         (setf i end)
                         op))) ops)
              (setf start (1+ i)))
      (literal (length control)))
    (unless nest (values (nreverse ops) t))))

(defun transform-format (form env)
  (let* ((s (environment-session env))
         (args (call-arguments s form))
         (control (second args)))
    (when (stringp control)
      (multiple-value-bind (plan valid) (parse-format-plan control)
        (when valid
          ;; Keep the control for streams that need directive callbacks.
          (when (member :fresh plan)
            (let ((out (world-stream-package (session-world s))))
              (return-from transform-format
                (if out
                    (list* (intern "%RUN-FRESH-PLAN" out) (first args) control
                           (list 'quote plan) (cddr args))
                    form))))
          (return-from transform-format (list* *format-plan* plan (first args) (cddr args))))))
    form))

(defparameter *sequence-scans*
  '(("COUNT" :count) ("COUNT-IF" :count :if)
    ("FIND" :find) ("FIND-IF" :find :if)
    ("POSITION" :position) ("POSITION-IF" :position :if)))

(defun named-designator (arg env)
  (when (and (consp arg) (member (first arg) '(function quote))
             (= 2 (length arg)) (second arg) (symbolp (second arg))
             (not (member (second arg) (environment-shadowed env)))
             (not (assoc (second arg) (environment-macros env)))
             (not (gethash (second arg) (session-macros (environment-session env)))))
    (second arg)))

(defun transform-scan (form env)
  ;; Replace only syntactically known designators. An unknown callback
  ;; or unsupported keyword must leave the original whole form intact.
  (let* ((s (environment-session env))
         (args (call-arguments s form))
         (scan (assoc (symbol-name (call-name s form)) *sequence-scans* :test #'string=))
         (kind (second scan)) (predicate (third scan))
         (key nil) (test 'eql) (seen nil))
    (unless (and (cdr args) (evenp (length args))) (return-from transform-scan form))
    (flet ((cl-name (name) (standard-name s name))
           (designator (arg)
             (or (named-designator arg env) (return-from transform-scan form))))
      (when predicate (setf test (designator (first args))))
      (loop for (option value) on (cddr args) by #'cddr do
        (when (member option seen) (return-from transform-scan form))
        (push option seen)
        (case option
          (:key (when value (setf key (designator value))))
          (:test (when predicate (return-from transform-scan form))
                 (setf test (designator value)))
          (otherwise (return-from transform-scan form))))
      (let* ((item (make-symbol "ITEM")) (seq (make-symbol "SEQUENCE"))
             (listp (make-symbol "LISTP")) (limit (make-symbol "LIMIT"))
             (i (make-symbol "INDEX")) (result (make-symbol "RESULT"))
             (done (make-symbol "DONE")) (value (make-symbol "VALUE"))
             (setf (cl-name "SETF"))
             (projected (if key (list key value) value))
             (match (if predicate (list test projected) (list test item projected))))
        ;; Share the callback site between traversal paths. DONE must be
        ;; independent of RESULT because a successful FIND can return NIL.
        (flet ((scan (listp-form access)
                 `(let* ((,listp ,listp-form)
                         (,limit (if ,listp nil (,(cl-name "LENGTH") ,seq)))
                         (,i 0) (,result ,(when (eq kind :count) 0)) (,done nil))
                    (,(cl-name "LOOP") ,(make-symbol "WHILE")
                     (if ,done nil (if ,listp ,seq (not (eq ,i ,limit))))
                     ,(make-symbol "DO")
                     (let ((,value (if ,listp (car ,seq) (,(cl-name access) ,seq ,i))))
                       (if ,match
                           ,(if (eq kind :count)
                                `(,setf ,result (+ ,result 1))
                                `(progn (,setf ,result ,(if (eq kind :find) value i))
                                        (,setf ,done t))))
                       (if ,listp (,setf ,seq (cdr ,seq)))
                       (,setf ,i (+ ,i 1))))
                    ,result))
               (direct (access)
                 ;; Characters are immediate, so EQL is EQ on a string.
                 ;; Elsewhere EQ settles EQL for immediate items.
                 (let* ((exit (make-symbol "SCAN")) (immediate (make-symbol "IMMEDIATE"))
                        (eql-test (and (not predicate) (eq test 'eql)))
                        (match (cond ((not eql-test) match)
                                     ((equal access "SCHAR") `(eq ,item ,value))
                                     (t `(if (eq ,item ,value) t
                                             (if ,immediate nil (eql ,item ,value)))))))
                   `(let ((,limit (,(cl-name "LENGTH") ,seq)) (,i 0)
                          (,result ,(when (eq kind :count) 0))
                          ,@(when (and eql-test (not (equal access "SCHAR")))
                              `((,immediate (,(cl-name "TYPEP") ,item
                                             '(,(cl-name "OR") ,(cl-name "FIXNUM")
                                               ,(cl-name "CHARACTER") ,(cl-name "SYMBOL")))))))
                      (,(cl-name "BLOCK") ,exit
                        ;; One body form: the seed lowers LOOP WHILE test DO form.
                        (,(cl-name "LOOP") ,(make-symbol "WHILE") (< ,i ,limit) ,(make-symbol "DO")
                         (progn
                           (let ((,value (,(cl-name access) ,seq ,i)))
                             (if ,match
                                 ,(if (eq kind :count)
                                      `(,setf ,result (+ ,result 1))
                                      `(progn (,setf ,result ,(if (eq kind :find) value i))
                                              (,(cl-name "RETURN-FROM") ,exit nil)))))
                           (,setf ,i (+ ,i 1)))))
                      ,result))))
          `(let* (,@(unless predicate `((,item ,(first args))))
                  (,seq ,(second args)))
             ;; With the default EQL test and no key, give simple strings
             ;; and simple vectors their own direct element access. A
             ;; callback keeps its single shared site in the general scan.
             ,(if (or key predicate (not (eq test 'eql)))
                  (scan `(,(cl-name "LISTP") ,seq) "AREF")
                  `(if (,(cl-name "SIMPLE-STRING-P") ,seq)
                       ,(direct "SCHAR")
                       (if (,(cl-name "SIMPLE-VECTOR-P") ,seq)
                           ,(direct "SVREF")
                           ,(scan `(,(cl-name "LISTP") ,seq) "AREF"))))))))))

(defun identity-eql-literal-p (form)
  ;; CASE quotes each key. Inspect only a well-formed QUOTE and use
  ;; the target's immediate range even when running on the host.
  (let* ((quoted (and (consp form) (eq (car form) 'quote)
                      (consp (cdr form)) (null (cddr form))))
         (value (if quoted (second form) form)))
    (or (typep value '(signed-byte 63)) (characterp value)
        (and (symbolp value)
             (or quoted (null value) (eq value t) (keywordp value))))))

(defun transform-eql (form env)
  (let ((args (if (eq (car form) 'eql) (cdr form) (cddr form))))
    (if (and (= 2 (length args))
             (or (identity-eql-literal-p (first args))
                 (identity-eql-literal-p (second args)))
             (not (member 'eq (environment-shadowed env)))
             (not (assoc 'eq (environment-macros env))))
        (cons 'eq args)
        form)))

(defvar *ash-right* (make-symbol "ASH-RIGHT"))
(defvar *integer-product* (make-symbol "INTEGER-PRODUCT"))
(defvar *try-ash* (make-symbol "TRY-ASH"))

(defun checked-bit-identity (numbers operand)
  ;; Evaluate once. Bignums and invalid operands use the same integer
  ;; validation as the library's unary bit operations.
  (let ((value (gensym)))
    `(let ((,value ,operand))
       (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
           ,value
           (,(intern "%BIT-OPERAND" numbers) ,value)))))

(defvar *ash-count* (make-symbol "ASH-COUNT"))
(defvar *powers-of-two* (coerce (loop for i from 0 to 61 collect (ash 1 i)) 'simple-vector))

(defun configured-machine-target ()
  ;; Standalone host expanders can run before the ABI package exists.
  #+egcl egcl.abi::*machine-target*
  #-egcl (let* ((abi (find-package "EGCL.ABI"))
                (target (and abi (find-symbol "*MACHINE-TARGET*" abi))))
           (and target (boundp target) (symbol-value target))))

(defun x64-target-p () (eq (configured-machine-target) :x64))

(defun integer-kernel-target-p ()
  "True when the target emits the BIT-MEASURE and DIVIDE-IMMEDIATE operations."
  (member (configured-machine-target) '(:x64 :aarch64 :s390x :ppc64le)))

(defun transform-ash (form env)
  ;; The checked Core operation takes a positive magnitude. Decline
  ;; before negating counts outside its range, including MIN-FIXNUM.
  (let* ((s (environment-session env))
         (args (call-arguments s form)))
    (unless (= 2 (length args)) (return-from transform-ash form))
    (let ((count (second args)) (numbers (world-number-package (session-world s))))
      (cond ((and numbers (eql count 0)) (checked-bit-identity numbers (first args)))
            ((typep count '(integer -62 -1))
             (list *ash-right* (first args) (- count)))
            ;; Keep the integer contract and the exact overflow path in
            ;; one operation so a successful T2 guard proves the result.
            ((and numbers (typep count '(integer 1 61)) (x64-target-p))
             (list *integer-product* (first args) (ash 1 count)))
            ;; The checked product promotes overflow. Keep ASH's integer
            ;; contract for other operands and quote the count on fallback
            ;; so that this transform does not expand its own call.
            ((and numbers (typep count '(integer 1 61)))
             (let ((value (gensym)))
               `(let ((,value ,(first args)))
                  (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
                      (,(intern "%PRODUCT" numbers) ,value ,(ash 1 count))
                      (,(standard-name s "ASH") ,value ',count)))))
            ;; A computed count. The shift probe returns NIL if either
            ;; operand or the exact result needs the general operation.
            ;; The general call names *ASH-COUNT* so it stays a call.
            ((and numbers (or (symbolp count) (and (consp count) (not (eq (car count) 'quote))))
                  (not (eq count *ash-count*)))
             (let* ((value (gensym "VALUE"))
                    (fallback `(,(standard-name s "ASH") ,value ,*ash-count*)))
               `(let ((,value ,(first args)) (,*ash-count* ,count))
                  ,(if (member (configured-machine-target) '(:x64 :aarch64))
                       (let ((result (gensym "SHIFT")))
                         `(let ((,result (,*try-ash* ,value ,*ash-count*)))
                            (if ,result ,result ,fallback)))
                       `(if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
                            (if (,*fixnum-test* ,*ash-count* -62 -1)
                                (,*ash-right* ,value (- 0 ,*ash-count*))
                                (if (,*fixnum-test* ,*ash-count* 0 61)
                                    (,(intern "%PRODUCT" numbers) ,value
                                     (,(standard-name s "SVREF") ',*powers-of-two* ,*ash-count*))
                                    ,fallback))
                            ,fallback)))))
            (t form)))))

(defun mask-fixnum (env operand mask fallback &optional (shift 0))
  ;; Bind once so neither the test nor the fallback repeats side effects.
  (let ((op (standard-name (environment-session env) "LOGAND")) (value (gensym)))
    (unless (or (member op (environment-shadowed env))
                (member op (environment-notinline env))
                (assoc op (environment-macros env)))
      `(let ((,value ,operand))
         (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
             (,op ,(if (zerop shift) value (list *ash-right* value shift)) ,mask)
             ,(funcall fallback value))))))

(defvar *fixnum-mod* (make-symbol "FIXNUM-MOD"))
(defvar *divide-immediate* (make-symbol "DIVIDE-IMMEDIATE"))

(defvar *bit-measure* (make-symbol "BIT-MEASURE"))
;; The general calls below name this variable, so they stay calls.
(defvar *measured* (make-symbol "MEASURED"))

(defun transform-bit-measure (form env)
  (let* ((s (environment-session env)) (name (call-name s form)) (value *measured*)
         (args (call-arguments s form)))
    (if (and (integer-kernel-target-p) (world-number-package (session-world s)) (= (length args) 1)
             (not (eq (first args) value)))
        `(let ((,value ,(first args)))
           (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
               (,*bit-measure* ,(if (eq name (standard-name s "LOGCOUNT")) :logcount :integer-length) ,value)
               (,name ,value)))
        form)))

(defun transform-logbitp (form env)
  ;; A shift by up to 62 leaves the requested bit, or the sign, in the
  ;; low position. Test the index first, as it is evaluated first.
  (let* ((s (environment-session env)) (name (call-name s form))
         (args (call-arguments s form))
         (and-op (standard-name s "LOGAND")) (index (gensym)) (value *measured*))
    (if (and (world-number-package (session-world s)) (= (length args) 2)
             (not (eq (second args) value))
             (notany (lambda (op) (or (member op (environment-shadowed env))
                                      (member op (environment-notinline env))
                                      (assoc op (environment-macros env))))
                     (list and-op 'eq)))
        `(let* ((,index ,(first args)) (,value ,(second args)))
           (if (if (,*fixnum-test* ,index 0 62)
                   (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
                   nil)
               (if (eq (,and-op (,*ash-right* ,value ,index) 1) 0) nil t)
               (,name ,index ,value)))
        form)))

(defun transform-abs (form env)
  ;; The most negative fixnum has no fixnum negation. Leave it, and every
  ;; other number type, to the function.
  (let* ((s (environment-session env)) (name (call-name s form)) (value *measured*)
         (args (call-arguments s form)))
    (if (and (world-number-package (session-world s)) (= (length args) 1)
             (not (eq (first args) value))
             (not (member '- (environment-shadowed env)))
             (not (member '- (environment-notinline env)))
             (not (assoc '- (environment-macros env))))
        `(let ((,value ,(first args)))
           (if (,*fixnum-test* ,value 0 4611686018427387903)
               ,value
               (if (,*fixnum-test* ,value -4611686018427387903 -1)
                   (- 0 ,value)
                   (,name ,value))))
        form)))

(defvar *literal-test* (make-symbol "LITERAL-TEST"))

(defun transform-literal-comparison (form env)
  ;; STRING= or EQUAL of a value and a short Latin-1 literal. The probe
  ;; answers for simple strings. Symbols, displaced strings and other
  ;; objects still reach the function, with its conditions.
  (let* ((s (environment-session env)) (name (call-name s form)) (value *measured*)
         (args (call-arguments s form))
         (literal (find-if #'stringp args)) (result (gensym)))
    (if (and (x64-target-p) (world-sequence-package (session-world s)) (= (length args) 2)
             (= 1 (count-if #'stringp args)) (not (member value args))
             (<= (length literal) 16)
             (every (lambda (char) (< (char-code char) 256)) literal)
             (not (member 'eq (environment-shadowed env)))
             (not (member 'eq (environment-notinline env)))
             (not (assoc 'eq (environment-macros env))))
        `(let* ((,value ,(find-if-not #'stringp args))
                (,result (,*literal-test* ',(map 'list #'char-code literal) ,value)))
           (if (eq ,result 1) t
               (if (eq ,result 0) nil
                   ,(cons name (mapcar (lambda (arg) (if (eq arg literal) arg value)) args)))))
        form)))

(defvar *fixnum-divide* (make-symbol "FIXNUM-DIVIDE"))
(defvar *division-remainder* (make-symbol "DIVISION-REMAINDER"))
;; The general call names this variable, so it stays a call.
(defvar *divisor* (make-symbol "DIVISOR"))

(defun transform-division (form env)
  ;; Any other divisor. Inline a positive fixnum, the common case, and
  ;; leave the sign, zero and overflow cases to the function.
  (let* ((s (environment-session env)) (name (call-name s form))
         (args (call-arguments s form))
         (value (gensym)) (quotient (gensym)))
    (if (and (x64-target-p) (world-number-package (session-world s)) (= (length args) 2)
             (not (eq (second args) *divisor*))
             (or (symbolp (second args))
                 (and (consp (second args)) (not (eq (car (second args)) 'quote)))))
        `(let* ((,value ,(first args)) (,*divisor* ,(second args)))
           (if (if (,*fixnum-test* ,*divisor* 1 4611686018427387903)
                   (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
                   nil)
               ,(flet ((divide (kind) (list *fixnum-divide* kind value *divisor*)))
                  (cond ((eq name (standard-name s "REM")) (divide :rem))
                        ((eq name (standard-name s "MOD")) (divide :mod))
                        (t `(let ((,quotient ,(divide (if (eq name (standard-name s "FLOOR")) :floor :truncate))))
                              (,(standard-name s "VALUES") ,quotient
                               (,*division-remainder* ,value ,quotient ,*divisor*))))))
               (,name ,value ,*divisor*)))
        form)))

(defun transform-constant-division (form env)
  ;; TRUNCATE, REM, FLOOR and MOD of a fixnum by a small constant.
  ;; Each result is a separate pure operation, so a caller that wants
  ;; only the quotient does not pay for the remainder. Quote the divisor
  ;; in the generic call to prevent re-expansion.
  (let* ((s (environment-session env))
         (args (call-arguments s form))
         (divisor (second args)))
    (if (and (integer-kernel-target-p) (world-number-package (session-world s)) (= (length args) 2)
             (typep divisor '(integer 2 #x3fffffff)))
        (let* ((name (call-name s form)) (value (gensym))
               (kinds (cond ((eq name (standard-name s "TRUNCATE")) '(:truncate :rem))
                            ((eq name (standard-name s "FLOOR")) '(:floor :mod))
                            ((eq name (standard-name s "REM")) '(:rem))
                            (t '(:mod))))
               (results (mapcar (lambda (kind) (list *divide-immediate* kind divisor value)) kinds)))
          `(let ((,value ,(first args)))
             (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
                 ,(if (cdr results) (cons (standard-name s "VALUES") results) (first results))
                 (,name ,value ',divisor))))
        (transform-division form env))))

(defun divisibility-test (s env form)
  ;; (MOD X D) or (REM X D) for a fixnum X and a literal D that is not
  ;; a power of two: test for a zero remainder without computing it.
  ;; Return a form that is true exactly when the remainder is zero.
  (let ((names (list (standard-name s "MOD") (standard-name s "REM"))))
    (when (and (integer-kernel-target-p) (world-number-package (session-world s))
               (consp form) (member (car form) names) (= (length form) 3)
               (typep (third form) '(integer 3 #x3fffffff))
               (not (zerop (logand (third form) (1- (third form)))))
               (notany (lambda (op) (or (member op (environment-shadowed env))
                                        (member op (environment-notinline env))
                                        (assoc op (environment-macros env))))
                       (cons 'eq names)))
      (let ((value (gensym)) (divisor (third form)))
        `(let ((,value ,(second form)))
           (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
               (eq (,*divide-immediate* :divisible ,divisor ,value) 0)
               (,(standard-name s "ZEROP") (,(car form) ,value ',divisor))))))))

(defun transform-zerop (form env)
  (let* ((s (environment-session env)) (args (call-arguments s form)))
    (or (and (= (length args) 1) (divisibility-test s env (first args)))
        form)))

(defun transform-mod (form env)
  (let* ((s (environment-session env))
         (args (call-arguments s form))
         (divisor (second args)))
    ;; MOD rounds down, so masking also works for negative dividends.
    ;; Quote the divisor in the generic call to prevent re-expansion.
    (flet ((fallback (value) (list (standard-name s "MOD") value (list 'quote divisor))))
      (or (and (world-number-package (session-world s)) (= (length args) 2)
               (typep divisor '(signed-byte 63)) (not (zerop divisor))
               (or (and (plusp divisor) (zerop (logand divisor (1- divisor)))
                        (mask-fixnum env (first args) (1- divisor) #'fallback))
                   (let ((inline (transform-constant-division form env)))
                     ;; A declined mask means LOGAND must not be inlined.
                     (unless (or (eq inline form) (zerop (logand divisor (1- divisor))))
                       inline))
                   (when (world-hash-package (session-world s))
                     (let ((value (gensym)))
                       `(let ((,value ,(first args)))
                          (if (,*fixnum-test* ,value -4611686018427387904 4611686018427387903)
                              (,*fixnum-mod* ,value ,divisor)
                              ,(fallback value)))))))
          (transform-division form env)))))

(defvar *low-bit-masks*
  (coerce (loop for width from 0 to 62 collect (ash 4611686018427387903 (- width 62)))
          'simple-vector))

(defun low-bit-extraction (s env spec operand)
  ;; BYTE validates its width before LDB evaluates the integer. For
  ;; short fields pass a mask instead of allocating a (size . position)
  ;; pair. Larger widths and invalid inputs still go through BYTE.
  (let ((mask (standard-name s "LOGAND")) (ref (standard-name s "SVREF"))
        (width (gensym)) (field (gensym)) (value (gensym)))
    (unless (some (lambda (op)
                    (or (member op (environment-notinline env))
                        (member op (environment-shadowed env))
                        (assoc op (environment-macros env))))
                  (list mask ref))
      `(let* ((,width ,(second spec))
              (,field (if (,*fixnum-test* ,width 0 62)
                          (,ref ',*low-bit-masks* ,width)
                          (,(car spec) ,width 0)))
              (,value ,operand))
         (if (,*fixnum-test* ,field 0 4611686018427387903)
             (,mask ,value ,field)
             (,(standard-name s "LDB") ,field ,value))))))

(defun transform-ldb (form env)
  ;; Target BYTE returns (size . position). Only LDB sees the literal
  ;; and never mutates it.
  (let* ((s (environment-session env))
         (args (call-arguments s form))
         (spec (first args)))
    (unless (and (world-number-package (session-world s)) (= (length args) 2)
                 (consp spec) (eq (car spec) (standard-name s "BYTE"))
                 (not (member (car spec) (environment-notinline env)))
                 (not (member (car spec) (environment-shadowed env)))
                 (not (assoc (car spec) (environment-macros env)))
                 (= (length spec) 3)
                 (typep (third spec) '(unsigned-byte 62)))
      (return-from transform-ldb form))
    (if (not (typep (second spec) '(unsigned-byte 62)))
        (or (and (eql (third spec) 0) (not (numberp (second spec)))
                 (low-bit-extraction s env spec (second args)))
            form)
        (let ((width (second spec)) (pos (third spec))
              (field (list 'quote (cons (second spec) (third spec)))))
          ;; A fixnum shifted past its sign bit has only sign extension.
          ;; Check the original operand once and keep it for the slow path.
          (or (and (<= width 62)
                   (mask-fixnum env (second args) (ash 4611686018427387903 (- width 62))
                                (lambda (value) (list (standard-name s "LDB") field value))
                                (min pos 62)))
              (list (standard-name s "LDB") field (second args)))))))

;; The general calls name these variables, so they stay calls.
(defvar *left-bits* (make-symbol "LEFT-BITS"))
(defvar *right-bits* (make-symbol "RIGHT-BITS"))

(defun constant-byte-mask (s env spec)
  ;; The mask of a literal BYTE that leaves the sign of a fixnum alone,
  ;; and its position.
  (when (and (consp spec) (eq (car spec) (standard-name s "BYTE")) (= (length spec) 3)
             (not (member (car spec) (environment-notinline env)))
             (not (member (car spec) (environment-shadowed env)))
             (not (assoc (car spec) (environment-macros env)))
             (typep (second spec) '(integer 1 61)) (typep (third spec) '(integer 0 60))
             (<= (+ (second spec) (third spec)) 61))
    (values (1- (ash 1 (second spec))) (third spec))))

(defun transform-bit-idiom (form env)
  ;; Build these from the inline fixnum operations. Bind each operand
  ;; once. Any operand that is not a fixnum reaches the function.
  (let* ((s (environment-session env)) (name (call-name s form)) (text (symbol-name name))
         (args (call-arguments s form))
         (a *left-bits*) (b *right-bits*)
         (names (mapcar (lambda (x) (standard-name s x)) '("LOGAND" "LOGIOR" "LOGXOR" "ASH"))))
    (labels ((op (index &rest operands) (cons (nth index names) operands))
             (inverse (x) (op 2 x -1))
             (guarded (values fast &optional (general values))
               `(let ,(mapcar #'list values args)
                  (if ,(reduce (lambda (value rest)
                                 (let ((test (list *fixnum-test* value -4611686018427387904 4611686018427387903)))
                                   (if rest (list 'if test rest nil) test)))
                               values :from-end t :initial-value nil)
                      ,fast
                      (,name ,@general)))))
      (cond ((or (null (world-number-package (session-world s)))
                 (intersection args (list a b))
                 (some (lambda (op) (or (member op (environment-shadowed env))
                                        (member op (environment-notinline env))
                                        (assoc op (environment-macros env))))
                       names))
             form)
            ((and (equal text "LOGNOT") (= (length args) 1)) (guarded (list a) (inverse a)))
            ((and (equal text "SIGNUM") (= (length args) 1))
             `(let ((,a ,(first args)))
                (if (,*fixnum-test* ,a 1 4611686018427387903) 1
                    (if (,*fixnum-test* ,a 0 0) 0
                        (if (,*fixnum-test* ,a -4611686018427387904 -1) -1
                            (,name ,a))))))
            ((equal text "EXPT")
             (if (and (= (length args) 2) (eql (first args) 2))
                 `(let ((,a ,(second args)))
                    (if (,*fixnum-test* ,a 0 61) ,(op 3 1 a) (,name 2 ,a)))
                 form))
            ((equal text "DPB")
             (multiple-value-bind (mask position)
                 (when (= (length args) 3) (constant-byte-mask s env (second args)))
               (if mask
                   (let ((spec (second args)))
                     (setf args (list (first args) (third args)))
                     (guarded (list a b)
                              (op 1 (op 0 b (lognot (ash mask position)))
                                  (op 3 (op 0 a mask) position))
                              (list a spec b)))
                   form)))
            ((and (= (length args) 2) (not (member text '("LOGNOT" "SIGNUM") :test #'equal)))
             (guarded (list a b)
                      (cond ((equal text "LOGANDC1") (op 0 (inverse a) b))
                            ((equal text "LOGANDC2") (op 0 a (inverse b)))
                            ((equal text "LOGORC1") (op 1 (inverse a) b))
                            ((equal text "LOGORC2") (op 1 a (inverse b)))
                            ((equal text "LOGNAND") (inverse (op 0 a b)))
                            (t (inverse (op 1 a b)))))) ; LOGNOR
            (t form)))))

(defvar *binary-logior* (make-symbol "BINARY-LOGIOR"))

(defvar *binary-logxor* (make-symbol "BINARY-LOGXOR"))

(defun transform-binary-comparison (form env)
  (let* ((s (environment-session env))
         (numbers (world-number-package (session-world s)))
         (args (call-arguments s form)))
    (unless (and numbers (= 2 (length args))
                 (not (member 'eq (environment-shadowed env)))
                 (not (member 'eq (environment-notinline env)))
                 (not (assoc 'eq (environment-macros env))))
      (return-from transform-binary-comparison form))
    ;; A remainder compared with a literal zero needs no remainder.
    (let ((test (cond ((eql (second args) 0) (divisibility-test s env (first args)))
                      ((eql (first args) 0) (divisibility-test s env (second args))))))
      (when test
        (return-from transform-binary-comparison
          (if (eq (call-name s form) (standard-name s "=")) test `(if ,test nil t)))))
    ;; Two operands need only one comparison. Preserve left-to-right
    ;; evaluation and let %NUMBER-EQUAL handle mixed numbers and errors.
    (let* ((x (gensym)) (y (gensym))
           (helper (intern "%NUMBER-EQUAL" numbers))
           (test `(if (if (,*fixnum-test* ,x -4611686018427387904 4611686018427387903)
                          (,*fixnum-test* ,y -4611686018427387904 4611686018427387903)
                          nil)
                      (eq ,x ,y)
                      (,helper ,x ,y))))
      `(let ((,x ,(first args)) (,y ,(second args)))
         ,(if (eq (call-name s form) (standard-name s "=")) test `(if ,test nil t))))))

(defun transform-binary-bit-operation (form env)
  (let* ((s (environment-session env))
         (numbers (world-number-package (session-world s)))
         (args (call-arguments s form))
         (op (call-name s form)))
    (when (and numbers (consp args) (null (rest args)))
      (return-from transform-binary-bit-operation (checked-bit-identity numbers (first args))))
    (unless (and numbers (<= 2 (length args) 6))
      (return-from transform-binary-bit-operation form))
    (let ((helper (if (eq op (standard-name s "LOGIOR")) *binary-logior* *binary-logxor*)))
      (if (null (cddr args))
          (cons helper args)
          ;; Evaluate every argument before the first type check.
          (let ((temps (loop repeat (length args) collect (gensym))))
            (list 'let (mapcar #'list temps args)
                  (reduce (lambda (lhs rhs) (list helper lhs rhs)) temps)))))))

(defun transform-fixed-arithmetic (form env)
  (let* ((s (environment-session env))
         (numbers (world-number-package (session-world s)))
         (args (call-arguments s form))
         (op (call-name s form)))
    (cond ((or (not numbers) (/= 2 (length args))) form)
          ((eq op (standard-name s "*")) (cons (intern "%PRODUCT" numbers) args))
          ;; Keep the first argument on ties, including mixed representations.
          ((or (member '< (environment-shadowed env))
               (member '< (environment-notinline env))) form)
          (t (let ((x (gensym)) (y (gensym)))
               `(let ((,x ,(first args)) (,y ,(second args)))
                  (if ,(if (eq op (standard-name s "MIN")) `(< ,y ,x) `(< ,x ,y))
                      ,y ,x)))))))

(defparameter *character-orders*
  '(("CHAR/=" eq nil t) ("CHAR-NOT-EQUAL" eq t t) ("CHAR=" eq) ("CHAR<" <) ("CHAR>" >) ("CHAR<=" <=) ("CHAR>=" >=)
    ("CHAR-EQUAL" eq t) ("CHAR-LESSP" < t) ("CHAR-GREATERP" > t)
    ("CHAR-NOT-GREATERP" <= t) ("CHAR-NOT-LESSP" >= t)))

(defun transform-character-order (form env)
  (let* ((s (environment-session env))
         (sequences (world-sequence-package (session-world s)))
         (args (call-arguments s form))
         (rule (assoc (symbol-name (call-name s form)) *character-orders* :test #'string=))
         (op (second rule)) (code (standard-name s "CHAR-CODE")))
    (unless (and sequences (<= 2 (length args) (if (fourth rule) 2 3))
                 (not (member code (environment-shadowed env)))
                 (not (member op (environment-shadowed env))))
      (return-from transform-character-order form))
    ;; Evaluate all operands before checking the first. Check the final
    ;; character only if the first comparison succeeded, as in %CHAR-RELATION.
    (let ((a (gensym)) (b (gensym)) (c (gensym)) (middle (gensym)) (left (gensym)))
      (flet ((key (x)
               (if (third rule)
                   (list code (list (intern "%CHAR-UPCASE" sequences) x))
                   (list code x))))
        `(let ((,a ,(first args)) (,b ,(second args)) ,@(when (cddr args) `((,c ,(third args)))))
           (let ((,left ,(key a)) (,middle ,(key b)))
             ,(if (cddr args)
                  `(if (,op ,left ,middle) (,op ,middle ,(key c)) nil)
                  (if (fourth rule) `(if (,op ,left ,middle) nil t) `(,op ,left ,middle)))))))))

(defun transform-ordered-triple (form env)
  (let* ((s (environment-session env))
         (args (call-arguments s form)))
    (if (and (= (length args) 3) (world-number-package (session-world s)))
        (let ((op (call-name s form)) (a (gensym)) (b (gensym)) (c (gensym)))
          `(let ((,a ,(first args)) (,b ,(second args)) (,c ,(third args)))
             (if (,op ,a ,b) (,op ,b ,c) nil)))
        form)))

(defun transform-parity (form env)
  (let* ((s (environment-session env))
         (args (call-arguments s form)))
    (if (= 1 (length args))
        (list 'eq (list (standard-name s "LOGAND") (first args) 1)
              (if (eq (call-name s form) (standard-name s "ODDP")) 1 0))
        form)))

(defvar *require-result* (make-symbol "REQUIRE-RESULT"))

(defun sequence-type (s spec env)
  ;; Return a storage policy and an optional exact dimension.
  (setf spec (expand-derived-type s spec env))
  (let* ((name (if (consp spec) (car spec) spec))
         (options (when (consp spec) (cdr spec))))
    (flet ((result (kind dimensions)
             (cond ((or (null dimensions) (equal dimensions '(*))) kind)
                   ((and (null (cdr dimensions))
                         (typep (car dimensions) '(integer 0 4294967293)))
                    (values kind (car dimensions))))))
      (cond ((eq spec 'list) :list)
            ((eq name 'simple-vector) (result :simple options))
            ((eq name (standard-name s "BIT-VECTOR")) (result :bits options))
            ((eq name (standard-name s "SIMPLE-BIT-VECTOR")) (result :simple-bits options))
            ((member name (list (standard-name s "STRING") (standard-name s "SIMPLE-STRING")))
             (result :string options))
            ((member name (list (standard-name s "BASE-STRING") (standard-name s "SIMPLE-BASE-STRING")))
             (result :base-string options))
            ((and (eq name (standard-name s "SIMPLE-ARRAY"))
                  (consp options) (consp (cdr options)) (null (cddr options))
                  (consp (second options)) (null (cdr (second options))))
             (let ((element (expand-derived-type s (first options) env)))
               (cond ((equal element '(unsigned-byte 8)) (result :simple-octets (second options)))
                     ((equal element '(unsigned-byte 16)) (result :simple-u16s (second options)))
                     ((equal element '(signed-byte 16)) (result :simple-i16s (second options)))
                     ((eq element t)
                      (result :simple (second options))))))
            ((eq name (standard-name s "VECTOR"))
             (let ((element (if options (expand-derived-type s (first options) env) '*)))
               (result (cond ((eq element '*) :vector)
                             ((eq element t) :general)
                             ((eq element (standard-name s "CHARACTER")) :string)
                             ((member element (list (standard-name s "BASE-CHAR")
                                                    (standard-name s "STANDARD-CHAR"))) :base-string)
                             ((or (eq element (standard-name s "BIT"))
                                  (equal element '(unsigned-byte 1))) :bits)
                             ((equal element '(unsigned-byte 8)) :octets)
                             ((equal element '(unsigned-byte 16)) :u16s)
                             ((equal element '(signed-byte 16)) :i16s))
                       (rest options))))))))

(defun transform-character-io (form env)
  ;; Supply omitted defaults at direct call sites. Keep the recursive
  ;; argument on the public entry so its evaluation remains observable.
  (let* ((s (environment-session env))
         (w (session-world s))
         (in (world-input-package w))
         (out (world-stream-package w))
         (args (call-arguments s form))
         (n (length args))
         (fn (call-name s form)))
    (cond ((and out (zerop n) (eq fn (standard-name s "MAKE-STRING-OUTPUT-STREAM")))
           (list (intern "%OPEN-BUFFERED" out)))
          ((and out (eq fn (standard-name s "WRITE-STRING")))
           ;; Pass only literal keywords in source order. Leave reordered,
           ;; repeated and computed options to the public entry.
           (let ((options (cddr args)) (start 0) (end nil))
             (when (and options (eq (first options) :start) (rest options))
               (setf start (second options) options (cddr options)))
             (when (and options (eq (first options) :end) (rest options))
               (setf end (second options) options (cddr options)))
             (if (and (>= n 2) (null options))
                 (list (intern "%WRITE-STRING-TO" out) (first args) (second args) start end)
                 form)))
          ((and out (= n 2) (eq fn (standard-name s "WRITE-CHAR")))
           (cons (intern "%WRITE-CHAR-TO" out) args))
          ((and in (<= 1 n 3) (eq fn (standard-name s "READ-CHAR")))
           (list (intern "%READ-CHAR-FROM" in) (first args)
                 (if (= n 1) t (second args)) (third args)))
          ((and in (<= 2 n 4) (eq fn (standard-name s "PEEK-CHAR")))
           (let ((errorp (if (= n 2) t (third args))))
             (if (and (eq (first args) t) (x64-target-p))
                 (list (intern "%PEEK-NONSPACE-FROM" in) (second args) errorp (fourth args))
                 (list (intern "%PEEK-CHAR-FROM" in) (first args) (second args) errorp (fourth args)))))
          (t form))))

(defun transform-default-search (form env)
  ;; The compiler expander has ruled out local bindings and NOTINLINE.
  ;; The two required arguments are both data, even when they are symbols.
  (let* ((s (environment-session env))
         (seq (world-sequence-package (session-world s)))
         (args (call-arguments s form))
         (fn (call-name s form)))
    (if (and seq (= (length args) 2))
        (cons (intern (cond ((eq fn (standard-name s "MEMBER")) "%MEMBER-DEFAULT")
                            ((eq fn (standard-name s "ASSOC")) "%ASSOC-DEFAULT")
                            ((eq fn (standard-name s "RASSOC")) "%RASSOC-EQ")
                            (t (return-from transform-default-search form))) seq)
              args)
        form)))

(defun transform-apply-sequence (form env)
  (let* ((s (environment-session env))
         (sequences (world-sequence-package (session-world s)))
         (args (call-arguments s form))
         (fn (standard-name s "CONCATENATE"))
         (type (second args)))
    (when (and sequences (= (length args) 3)
               (eq (named-designator (first args) env) fn)
               (not (member fn (environment-notinline env)))
               (consp type) (eq (car type) 'quote) (= (length type) 2)
               ;; A derived type may carry a dimension or require an
               ;; expander. Leave it to the ordinary call.
               (member (second type)
                       (list 'list 'simple-vector (standard-name s "VECTOR")
                             (standard-name s "STRING") (standard-name s "SIMPLE-STRING")
                             (standard-name s "BASE-STRING") (standard-name s "SIMPLE-BASE-STRING")
                             (standard-name s "BIT-VECTOR") (standard-name s "SIMPLE-BIT-VECTOR"))))
      (let ((kind (sequence-type s (second type) env)))
        (when kind
          (return-from transform-apply-sequence
            (list (intern "%APPLY-JOIN" sequences) type kind (third args))))))
    form))

(defun joinable-subseq-p (form env)
  ;; An earlier slice must be copied before a later argument can mutate it.
  (let ((s (environment-session env)))
    (and (consp form) (eq (car form) (standard-name s "SUBSEQ"))
         (member (length form) '(3 4))
         (named-designator (list 'function (car form)) env)
         (not (member (car form) (environment-notinline env))))))

(defun transform-sequence-result (form env)
  (let* ((s (environment-session env)) (name (call-name s form))
         (map-p (eq name (standard-name s "MAP")))
         (coerce-p (eq name (standard-name s "COERCE")))
         (args (call-arguments s form))
         (type (if coerce-p (second args) (first args)))
         (sources (cond (map-p (cddr args)) (coerce-p (list (first args))) (t (cdr args))))
         (fn (when map-p (named-designator (second args) env))))
    (unless (and args (or (not map-p) (and fn sources))
                 (or (not coerce-p) (= (length args) 2))
                 (or (null type) (and (consp type) (eq 'quote (car type)) (= 2 (length type)))))
      (return-from transform-sequence-result form))
    (multiple-value-bind (kind dimension)
        (if (and map-p (null (second type))) :discard (sequence-type s (second type) env))
      (unless kind (return-from transform-sequence-result form))
      ;; Only the resident compiler can link the sequence library helper.
      ;; It handles mixed sources, so the caller needs no LISTP tests.
      (let* ((join (and (eq kind :string) (not map-p) (not coerce-p)
                        (world-resident (session-world s))
                        (world-sequence-package (session-world s))))
             (last-source (and join (car (last sources))))
             (start (and (joinable-subseq-p last-source env) (make-symbol "START")))
             (head (make-symbol "HEAD"))
             (seqs (loop repeat (length sources) collect (make-symbol "SEQUENCE")))
             (lengths (loop repeat (length sources) collect (make-symbol "LENGTH")))
             (slice (and start (car (last seqs))))
             (lists (loop repeat (length sources) collect (make-symbol "LISTP")))
             (size (make-symbol "SIZE")) (out (make-symbol "OUTPUT"))
             (pos (make-symbol "POSITION")) (i (make-symbol "INDEX"))
             (setf (standard-name s "SETF")) (aref (standard-name s "AREF"))
             (dotimes (standard-name s "DOTIMES")) (make-array (standard-name s "MAKE-ARRAY")))
        (labels ((read-element (seq listp)
                   `(if ,listp (let ((,head (car ,seq))) (,setf ,seq (cdr ,seq)) ,head)
                        (,aref ,seq ,i)))
                 (write-element (index value)
                   (if (eq kind :discard) value `(,setf (,aref ,out ,index) ,value)))
                 (allocate ()
                   (case kind
                     (:discard nil)
                     (:string (list (standard-name s "MAKE-STRING") size))
                     (:base-string (list (standard-name s "MAKE-STRING") size :element-type
                                         (list 'quote (standard-name s "BASE-CHAR"))))
                     ((:bits :simple-bits) `(,make-array ,size :element-type ',(standard-name s "BIT")))
                     ((:octets :simple-octets) `(,make-array ,size :element-type '(unsigned-byte 8)))
                     ((:u16s :simple-u16s) `(,make-array ,size :element-type '(unsigned-byte 16)))
                     ((:i16s :simple-i16s) `(,make-array ,size :element-type '(signed-byte 16)))
                     (t (list make-array size))))
                 (identity-test (seq listp)
                   (case kind
                     (:list listp)
                     (:vector `(not ,listp))
                     (:simple (list (standard-name s "SIMPLE-VECTOR-P") seq))
                     ((:string :base-string)
                      ;; STRING accepts either width. VECTOR and BASE-STRING
                      ;; specify the required storage, even for ASCII data.
                      (list (standard-name s "TYPEP") seq type))
                     (:bits (list (standard-name s "BIT-VECTOR-P") seq))
                     (:simple-bits (list (standard-name s "SIMPLE-BIT-VECTOR-P") seq))
                     (:octets (identity-octets seq))
                     (:simple-octets
                      (list (standard-name s "TYPEP") seq
                            `(quote (,(standard-name s "SIMPLE-ARRAY") (unsigned-byte 8) (*)))))
                     ((:u16s :simple-u16s :i16s :simple-i16s)
                      (list (standard-name s "TYPEP") seq type))
                     (:general `(and (not ,listp)
                                     (eq (,(standard-name s "ARRAY-ELEMENT-TYPE") ,seq) t)))))
                 (identity-octets (seq)
                   (list (standard-name s "TYPEP") seq
                         (list 'quote (list (standard-name s "VECTOR") '(unsigned-byte 8)))))
                 (finish ()
                   (if (eq kind :list)
                       (let ((result (make-symbol "LIST")))
                         `(let ((,result nil))
                            (,dotimes (,i ,size ,result)
                              (,setf ,result (cons (,aref ,out (- (- ,size 1) ,i)) ,result)))))
                       out))
                 (already-matches (seq listp)
                   ;; An array type constrains capacity. A conversion copies
                   ;; only active elements, so the two lengths may differ.
                   (let ((test (identity-test seq listp)))
                     (if dimension
                         `(if ,test (eq (,(standard-name s "ARRAY-TOTAL-SIZE") ,seq) ,dimension))
                         test)))
                 (build ()
                   `(progn
                      ,@(when dimension `((,*require-result* (eq ,size ,dimension))))
                      (let ((,out ,(allocate)) ,@(unless map-p `((,pos 0))))
                        ,@(if map-p
                              (list `(,dotimes (,i ,size)
                                       ,(write-element i (cons fn (mapcar #'read-element seqs lists)))))
                              (loop for seq in seqs for listp in lists for len in lengths
                                    collect (if join
                                                `(,setf ,pos (,(intern "%JOIN-STRING-SLICE" join)
                                                              ,out ,pos ,seq ,(if (eq seq slice) start 0) ,len))
                                                `(,dotimes (,i ,len)
                                                   ,(write-element pos (read-element seq listp))
                                                   (,setf ,pos (+ ,pos 1))))))
                        ,(finish)))))
          ;; Bind all inputs before inspecting even the first length.
          `(let* (,@(loop for seq in seqs for source in sources for len in lengths
                          append (if (eq seq slice)
                                     `((,seq ,(second source)) (,start ,(third source))
                                       (,len (,(intern "%SPAN" join) ,seq ,start ,(fourth source))))
                                     `((,seq ,source))))
                  ,@(loop for seq in seqs for len in lengths for listp in lists
                          unless (eq seq slice)
                            append `((,len (,(standard-name s "LENGTH") ,seq))
                                     ,@(unless join
                                         `((,listp (,(standard-name s "LISTP") ,seq))))))
                  (,size ,(or (first lengths) 0)))
             ,@(loop for len in (rest lengths)
                     collect (if map-p
                                 `(if (,(standard-name s "TYPEP") (- ,size ,len)
                                         '(integer 1 4294967293))
                                      (,setf ,size ,len))
                                 `(,setf ,size (+ ,size ,len))))
             ,(if coerce-p
                  `(if ,(already-matches (first seqs) (first lists)) ,(first seqs) ,(build))
                  (build))))))))

(defun transform-mapcar (form env)
  (let* ((s (environment-session env))
         (pkg (world-package-library (session-world s)))
         (args (call-arguments s form))
         (fn (named-designator (first args) env)))
    (unless (and pkg fn (cdr args)) (return-from transform-mapcar form))
    ;; Bind every input before testing the shortest cursor. Never prewalk
    ;; a longer list or construct an APPLY packet for a known callback.
    (let ((cursors (loop for source in (cdr args) collect (make-symbol "CURSOR")))
          (head (make-symbol "HEAD")) (last (make-symbol "LAST"))
          (set (standard-name s "SETF")) (listp (standard-name s "LISTP")))
      ;; A unary traversal starts the result with the first callback.
      ;; An empty input neither calls the function nor allocates a cell.
      (unless (cdr cursors)
        (let ((cursor (car cursors)))
          (return-from transform-mapcar
            `(let* ((,cursor ,(second args)))
               (,*require-result* (,listp ,cursor))
               (,(standard-name s "WHEN") ,cursor
                 (let* ((,head (list (,fn (car ,cursor)))) (,last ,head))
                   (,set ,cursor (cdr ,cursor))
                   (,(standard-name s "LOOP") :while ,cursor :do
                     (progn
                       (,set ,last (,(intern "%WRITE-CDR" pkg) ,last (list (,fn (car ,cursor)))))
                       (,set ,cursor (cdr ,cursor))))
                   ,head))))))
      `(let* (,@(mapcar #'list cursors (cdr args))
              (,head (cons nil nil)) (,last ,head))
         ,@(loop for x in cursors collect `(,*require-result* (,listp ,x)))
         (,(standard-name s "LOOP") :while (and ,@cursors) :do
           (progn
             (,set ,last (,(intern "%WRITE-CDR" pkg) ,last
                          (list (,fn ,@(loop for x in cursors collect `(car ,x))))))
             ,@(loop for x in cursors collect `(,set ,x (cdr ,x)))))
         (cdr ,head)))))

(defparameter *ordinal-accessors* '(first second third fourth fifth sixth seventh eighth ninth tenth))

(defun accessor-cell (name arg)
  (loop repeat (position name *ordinal-accessors*) do (setf arg (list 'cdr arg)))
  arg)

(defun transform-accessor (form env)
  (let* ((s (environment-session env)) (name (call-name s form))
         (args (call-arguments s form)))
    (cond ((/= (length args) 1) form)
          ((member name *composed-accessors*)
           (let ((text (symbol-name name)) (value (car args)))
             (loop for i downfrom (- (length text) 2) to 1
                   do (setf value (list (if (char= (char text i) #\A) 'car 'cdr) value)))
             value))
          ((eq name 'rest) (list 'cdr (car args)))
          (t (list 'car (accessor-cell name (car args)))))))

(defun transform-identity (form env)
  (let* ((s (environment-session env))
         (args (call-arguments s form)))
    (if (= (length args) 1) (list (standard-name s "VALUES") (first args)) form)))

(defvar *case-input* (make-symbol "CASE-INPUT"))

(defun transform-case-test (form env)
  (let ((s (environment-session env)))
    (if (or (eq (car form) (standard-name s "FUNCALL")) (/= (length form) 2)
            (eq (second form) *case-input*))
        form
        (let ((code (make-symbol "CODE")) (c *case-input*)
              (test (standard-name s "TYPEP")))
          ;; ASCII classification needs no Unicode lookup or case conversion.
          `(let* ((,c ,(second form)) (,code (,(standard-name s "CHAR-CODE") ,c)))
             (if (,test ,code '(integer 0 127))
                 ,(let ((upper `(,test ,code '(integer 65 90)))
                        (lower `(,test ,code '(integer 97 122))))
                    (cond ((eq (car form) (standard-name s "UPPER-CASE-P")) upper)
                          ((eq (car form) (standard-name s "LOWER-CASE-P")) lower)
                          (t `(if ,upper t ,lower))))
                 (,(car form) ,c)))))))

(defvar *elt-sequence* (make-symbol "ELT-SEQUENCE"))

(defun transform-elt (form env)
  ;; Index simple vectors and strings directly. The general call that
  ;; remains names *ELT-SEQUENCE*, so it is not transformed again.
  (let ((s (environment-session env)))
    (if (or (eq (car form) (standard-name s "FUNCALL")) (/= (length form) 3)
            (eq (second form) *elt-sequence*))
        form
        (let ((index (make-symbol "INDEX")) (seq *elt-sequence*))
          `(let ((,seq ,(second form)) (,index ,(third form)))
             (if (,(standard-name s "SIMPLE-VECTOR-P") ,seq)
                 (,(standard-name s "SVREF") ,seq ,index)
                 (if (,(standard-name s "SIMPLE-STRING-P") ,seq)
                     (,(standard-name s "SCHAR") ,seq ,index)
                     (,(car form) ,seq ,index))))))))

(defun install-constant-query (s)
  (setf (gethash (standard-name s "CONSTANTP") (session-helpers s))
        (lambda (form &optional env)
          (let ((view (checked-environment s env)))
            (known-constant-p (environment-session view)
                              (expand-for-core form view :compiler-macros nil))))))

(defun install-environment-helpers (s)
  (dolist (name (cons 'rest (append *ordinal-accessors* *composed-accessors*)))
    (setf (gethash name (session-compiler-macros s)) #'transform-accessor))
  (setf (gethash (standard-name s "MAPCAR") (session-compiler-macros s)) #'transform-mapcar)
  (setf (gethash (standard-name s "IDENTITY") (session-compiler-macros s)) #'transform-identity)
  (dolist (name '("READ-CHAR" "PEEK-CHAR" "WRITE-CHAR" "WRITE-STRING" "MAKE-STRING-OUTPUT-STREAM"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-character-io))
  (dolist (name '("MEMBER" "ASSOC" "RASSOC"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-default-search))
  (setf (gethash (standard-name s "APPLY") (session-compiler-macros s)) #'transform-apply-sequence)
  (dolist (name '("UPPER-CASE-P" "LOWER-CASE-P" "BOTH-CASE-P"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-case-test))
  (setf (gethash (standard-name s "ELT") (session-compiler-macros s)) #'transform-elt)
  (dolist (name '("MAP" "CONCATENATE" "COERCE"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-sequence-result))
  (setf (gethash (standard-name s "ASH") (session-compiler-macros s)) #'transform-ash)
  (setf (gethash (standard-name s "MOD") (session-compiler-macros s)) #'transform-mod)
  (setf (gethash (standard-name s "ZEROP") (session-compiler-macros s)) #'transform-zerop)
  (dolist (name '("STRING=" "EQUAL"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-literal-comparison))
  (dolist (name '("LOGNOT" "LOGANDC1" "LOGANDC2" "LOGORC1" "LOGORC2" "LOGNAND" "LOGNOR"
                  "SIGNUM" "EXPT" "DPB"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-bit-idiom))
  (dolist (name '("LOGCOUNT" "INTEGER-LENGTH"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-bit-measure))
  (setf (gethash (standard-name s "LOGBITP") (session-compiler-macros s)) #'transform-logbitp)
  (setf (gethash (standard-name s "ABS") (session-compiler-macros s)) #'transform-abs)
  (dolist (name '("TRUNCATE" "REM" "FLOOR"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-constant-division))
  (setf (gethash (standard-name s "LDB") (session-compiler-macros s)) #'transform-ldb)
  (dolist (name '("*" "MIN" "MAX"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-fixed-arithmetic))
  (setf (gethash (standard-name s "PARSE-INTEGER") (session-compiler-macros s))
        (lambda (form env)
          (let* ((s (environment-session env))
                 (numbers (world-number-package (session-world s)))
                 (args (call-arguments s form)))
            (if (and numbers (= (length args) 1))
                (cons (intern "%PARSE-DECIMAL" numbers) args)
                form))))
  (dolist (rule *character-orders*)
    (setf (gethash (standard-name s (first rule)) (session-compiler-macros s))
          #'transform-character-order))
  (dolist (op '(< > <= >=))
    (setf (gethash op (session-compiler-macros s)) #'transform-ordered-triple))
  (dolist (name '("=" "/="))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-binary-comparison))
  (dolist (name '("LOGIOR" "LOGXOR"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-binary-bit-operation))
  (setf (gethash 'eql (session-compiler-macros s)) #'transform-eql)
  (dolist (name '("ODDP" "EVENP"))
    (setf (gethash (standard-name s name) (session-compiler-macros s)) #'transform-parity))
  (dolist (scan *sequence-scans*)
    (setf (gethash (standard-name s (first scan)) (session-compiler-macros s)) #'transform-scan))
  (setf (gethash (standard-name s "FORMAT") (session-compiler-macros s)) #'transform-format)
  (setf (gethash (standard-name s "TYPEP") (session-compiler-macros s)) #'transform-typep)
  (setf (gethash (standard-name s "SLOT-VALUE") (session-compiler-macros s)) #'transform-slot-value)
  (flet ((helper (name fn)
           (setf (gethash (standard-name s name) (session-helpers s)) fn)))
    (helper "MACROEXPAND-1"
            (lambda (form &optional env)
              (multiple-value-bind (next changed)
                  (public-expansion-step form (checked-environment s env))
                (values next changed))))
    (helper "MACROEXPAND"
            (lambda (form &optional env)
              (multiple-value-bind (next origins)
                  (expand-for-core form (checked-environment s env) :compiler-macros nil :public t)
                (values next (not (null origins))))))
    (install-constant-query s)
    ;; Callers may pass NIL for the null lexical environment (CLHS 3.1.1.3.1),
    ;; but the built-in transforms read a compiler environment. Return a
    ;; function that supplies this session's root for NIL, the same one
    ;; for each expander.
    (let ((callable (make-hash-table :test 'eq)))
      (helper "COMPILER-MACRO-FUNCTION"
              (lambda (name &optional env)
                (let ((expander (compiler-expander name (checked-environment s env))))
                  (when expander
                    (or (gethash expander callable)
                        (setf (gethash expander callable)
                              (lambda (form env)
                                (funcall expander form (checked-environment s env))))))))))))
