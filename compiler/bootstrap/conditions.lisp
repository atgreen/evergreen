;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun condition-symbol (s name)
  (intern name (world-condition-package (session-world s))))

(defun restart-scope (s variable accessor frame body)
  (let ((stack (condition-symbol s variable)))
    `(let ((,stack (cons ,frame (,(condition-symbol s accessor)))))
       (declare (special ,stack))
       ,@body)))

(defun expand-associations (s form)
  (destructuring-bind (op condition items &rest body) form
    (declare (ignore op))
    (restart-scope s "*ASSOCIATIONS*" "%ASSOCIATIONS" `(cons ,condition ,items) body)))

(defun restart-object (s name action options casep)
  (unless (symbolp name) (error "Invalid restart name ~S" name))
  ;; RESTART-BIND supplies forms. Preserve evaluation order even when
  ;; the options occur in a different order from the structure slots.
  (let* ((fn (gensym "ACTION")) (bindings (list (list fn action)))
         (test nil) (report nil) (interactive nil))
    (loop while options for key = (pop options) do
      (unless options (error "Missing value for ~S" key))
      (let* ((value (pop options)) (temp (gensym "OPTION"))
             (form (if (and casep (not (and (eq key :report) (stringp value))))
                       `(function ,value) value)))
        (push (list temp form) bindings)
        (cond ((eq key (if casep :test :test-function)) (setf test temp))
              ((eq key (if casep :report :report-function)) (setf report temp))
              ((eq key (if casep :interactive :interactive-function)) (setf interactive temp))
              (t (error "Invalid restart option ~S" key)))))
    `(let ,(nreverse bindings)
       (,(condition-symbol s "%NEW-RESTART") ',name ,fn ,test ,report ,interactive))))

(defun expand-restart-bind (s form)
  (destructuring-bind (op bindings &rest body) form
    (declare (ignore op))
    (restart-scope s "*RESTARTS*" "%RESTARTS"
                   `(list ,@(loop for (name fn . options) in bindings
                                 collect (restart-object s name fn options nil))) body)))

(defun restart-return-test (s env expression)
  ;; Prove a direct lexical return without calling any user code. On a
  ;; miss (including non-fixnums) run the original test with the restarts
  ;; installed: even a comparison can signal and invoke a restart.
  (when (and (consp expression) (eq (car expression) 'if)
             (symbolp (third expression))
             (eq (second (variable-entry env (third expression))) :lexical))
    (let ((value (third expression)) (low -4611686018427387904) (high 4611686018427387903))
      (labels ((bound (a b strict)
                 (cond ((and (eq a value) (integerp b))
                        (setf high (min high (- b strict))))
                       ((and (integerp a) (eq b value))
                        (setf low (max low (+ a strict))))))
               (ordered (args strict)
                 (and (cdr args)
                      (loop for tail on args while (cdr tail)
                            always (bound (car tail) (cadr tail) strict))))
               (prove (test)
                 (when (consp test)
                   (let ((op (car test)) (args (cdr test)))
                     (cond ((or (member op (environment-shadowed env))
                                (member op (environment-notinline env))
                                (assoc op (environment-macros env))) nil)
                           ((eq op (standard-name s "AND")) (every #'prove args))
                           ((eq op (standard-name s "INTEGERP")) (equal args (list value)))
                           ((eq op '<) (ordered args 1))
                           ((eq op '<=) (ordered args 0))
                           ((eq op '>) (ordered (reverse args) 1))
                           ((eq op '>=) (ordered (reverse args) 0)))))))
        (when (and (prove (second expression)) (<= low high))
          (list *fixnum-test* value low high))))))

(defun expand-restart-case (s form env)
  ;; Capture the argument list, exit the protected scope, then bind
  ;; clause parameters. Cleanups and special restoration run first.
  (let* ((group (gensym "CLUSTER")) (done (gensym)) (escape (gensym))
         (choice (gensym)) (args (gensym)) (items nil) (cases nil)
         (block (standard-name s "BLOCK")) (exit (standard-name s "RETURN-FROM"))
         (single (and (cddr form) (null (cdddr form))))
         (expression (expand-for-core (second form) env :compiler-macros nil))
         (op (and (consp expression) (car expression)))
         (test (restart-return-test s env expression)))
    (loop for (name parameters . body) in (cddr form) for i from 0
          for options = (loop while (member (car body) '(:report :test :interactive))
                              collect (pop body) collect (pop body))
          do (when options (setf test nil))
             (push (restart-object s name
                     (if single escape `(cons ,escape ,i))
                     options t) items)
             ;; Check arity after the transfer. For zero or one required
             ;; argument the body needs neither a closure nor APPLY.
             (let ((apply (standard-name s "APPLY")) (var (car parameters)))
               (push (cond ((null parameters)
                            `(if ,args (,apply (lambda () nil) ,args)
                                 (let () ,@(definition-body body))))
                           ((and (null (cdr parameters)) var (symbolp var)
                                 (not (member var lambda-list-keywords)))
                            `(if (if ,args (cdr ,args) t)
                                 (,apply (lambda (,(gensym)) nil) ,args)
                                 (let ((,var (car ,args))) ,@(definition-body body))))
                           (t `(,apply (lambda ,parameters ,@body) ,args)))
                     cases)))
    (when (member op (list (standard-name s "ERROR") (standard-name s "SIGNAL")
                           (standard-name s "WARN") (standard-name s "CERROR")))
      ;; The cold dispatcher knows only conditions in the image. Resident
      ;; MAKE-CONDITION also resolves classes installed by loaded files.
      ;; Evaluate the datum and arguments once, before associating restarts.
      (let* ((c (gensym)) (datum (gensym)) (initargs (gensym))
             (control (when (eq op (standard-name s "CERROR")) (gensym)))
             (actuals (if control (cddr expression) (cdr expression)))
             (default (cond ((eq op (standard-name s "SIGNAL")) "SIMPLE-CONDITION")
                            ((eq op (standard-name s "WARN")) "SIMPLE-WARNING")
                            (t "SIMPLE-ERROR")))
             (coerce-form `(,(condition-symbol s "%COERCE-CONDITION")
                            ,datum ,initargs ',(standard-name s default))))
        (setf expression
              `(let* (,@(when control `((,control ,(second expression))))
                      (,datum ,(car actuals))
                      (,initargs (list ,@(cdr actuals)))
                      (,c ,(if (world-resident (session-world s))
                               `(if (symbolp ,datum)
                                    (apply (function ,(standard-name s "MAKE-CONDITION"))
                                           ,datum ,initargs)
                                    ,coerce-form)
                               coerce-form)))
                 (,(standard-name s "WITH-CONDITION-RESTARTS") ,c ,group
                   ,(if control
                        `(,(condition-symbol s "%CERROR-CONDITION") ,control ,c ,initargs)
                        `(,op ,c)))))))
    ;; %RUN-RESTART throws the argument list to a fresh private tag.
    ;; Multiple clauses also need an index to select the body after unwind.
    (let* ((protected
             `(,(standard-name s "CATCH") ,escape
                (let ((,group (list ,@(nreverse items))))
                  ,(restart-scope s "*RESTARTS*" "%RESTARTS" group
                                  `((,exit ,done ,expression))))))
           (ordinary
             `(let ((,escape (cons nil nil)))
                (,block ,done
                  ,(if single
                       `(let ((,args ,protected)) ,(car cases))
                       `(,(standard-name s "MULTIPLE-VALUE-BIND") (,choice ,args) ,protected
                          ,@(loop for clause in (nreverse cases) for i from 0
                                  collect `(if (eq ,choice ,i) (,exit ,done ,clause)))))))))
      (if test `(if ,test ,(third expression) ,ordinary) ordinary))))

(defun expand-check-type (s form &key host)
  (destructuring-bind (op place type &optional description) form
    (declare (ignore op))
    (let* ((datum (gensym "VALUE")) (retry (gensym "RETRY"))
           (test (if host (or (type-test-form s type datum :host t)
                              (error "Unsupported bootstrap CHECK-TYPE ~S" type))
                     `(,(standard-name s "TYPEP") ,datum ',type)))
           (correction
             (if host
                 `(restart-case (error 'type-error :datum ,datum :expected-type ',type)
                    (store-value (new) new))
                 `(,(condition-symbol s "%CHECK-TYPE-ERROR") ,datum ',type ,description))))
      ;; Read normally first. Each correction uses the lexical SETF
      ;; expansion, then reads again since a writer can normalize values.
      (flet ((name (x) (if host x (standard-name s (symbol-name x)))))
        `(let ((,datum ,place))
           (if ,test nil
               (,(name 'tagbody)
                  ,retry
                  (,(name 'setf) ,place ,correction)
                  (,(name 'setf) ,datum ,place)
                  (if ,test nil (,(name 'go) ,retry)))))))))

(defun expand-assert (s form)
  ;; Evergreen lib/boot.lisp retry protocol. Keep the successful path
  ;; free of restart allocation and argument evaluation.
  (destructuring-bind (op test &optional places &rest arguments) form
    (declare (ignore op))
    ;; PLACES name values a debugger would let the user store before
    ;; retrying. Without one, CONTINUE simply retries the test.
    (unless (listp places) (error "Invalid ASSERT places ~S" places))
    (let ((retry (gensym "RETRY")))
      `(,(standard-name s "TAGBODY") ,retry
        (if ,test nil
            (progn
              (,(standard-name s "RESTART-CASE")
               (,(standard-name s "ERROR")
                ,@(or arguments `("Assertion failed: ~S" ',test)))
               (,(standard-name s "CONTINUE") () :report "Retry assertion." nil))
              (,(standard-name s "GO") ,retry)))))))

(defun handler-test (s type)
  ;; A named condition already has a compact ancestry test. Let the
  ;; ordinary TYPEP transform compile other types in the binding's scope.
  (if (or (eq type t)
          (assoc type (session-compile-conditions s))
          (assoc type (world-condition-plans (session-world s))))
      `',type
      (let ((object (gensym)))
        `(lambda (,object) (,(standard-name s "TYPEP") ,object ',type)))))

(defun expand-handler-case (s form)
  ;; %DISPATCH throws the condition and clause number to the fresh
  ;; cluster. Run the selected clause only after leaving its handlers.
  (let* ((done (gensym)) (cluster (gensym)) (object (gensym)) (choice (gensym))
         (clauses (remove :no-error (cddr form) :key #'car))
         (success (assoc :no-error (cddr form)))
         (exit (standard-name s "RETURN-FROM"))
         (protected (if clauses
                        (restart-scope s "*HANDLERS*" "%HANDLERS" cluster (list (second form)))
                        (second form)))
         (normal (if success
                     (list (standard-name s "MULTIPLE-VALUE-CALL")
                           `(function (lambda ,@(cdr success))) protected)
                     protected)))
    (if (null clauses) normal
        `(let ((,cluster (list :case ,@(loop for (type) in clauses
                                             collect (handler-test s type)))))
           (,(standard-name s "BLOCK") ,done
             (,(standard-name s "MULTIPLE-VALUE-BIND") (,object ,choice)
                 (,(standard-name s "CATCH") ,cluster (,exit ,done ,normal))
               ,@(loop for (nil vars . body) in clauses for i from 0
                       do (unless (member (length vars) '(0 1)) (error "Invalid handler variables"))
                       collect `(if (eq ,choice ,i)
                                    (,exit ,done (let ,(when vars `((,(car vars) ,object)))
                                                   ,@body))))))))))

(defun install-condition-macros (s)
  ;; Use the same entry as failed declarations. Preserve evaluation order
  ;; and leave other initarg lists to the general condition constructor.
  (setf (gethash (standard-name s "ERROR") (session-compiler-macros s))
        (lambda (form env)
          (declare (ignore env))
          (if (and (eq (car form) (standard-name s "ERROR"))
                   (= (length form) 6)
                   (equal (second form) (list 'quote (standard-name s "TYPE-ERROR")))
                   (eq (third form) :datum) (eq (fifth form) :expected-type))
              (list (condition-symbol s "%DECLARED-TYPE-ERROR") (fourth form) (sixth form))
              form)))
  (flet ((install (name fn)
           (setf (gethash (standard-name s name) (session-macros s))
                 (lambda (form env) (declare (ignore env)) (funcall fn s form)))))
    (install "ASSERT" #'expand-assert)
    (install "CHECK-TYPE" #'expand-check-type)
    (install "WITH-CONDITION-RESTARTS" #'expand-associations)
    (install "RESTART-BIND" #'expand-restart-bind))
  (setf (gethash (standard-name s "RESTART-CASE") (session-macros s))
        (lambda (form env) (expand-restart-case s form env))
        (gethash (standard-name s "WITH-SIMPLE-RESTART") (session-macros s))
        (lambda (form env)
          (declare (ignore env))
          (destructuring-bind (op (name control &rest args) &rest body) form
            (declare (ignore op))
            (let ((stream (gensym)))
              `(,(standard-name s "RESTART-CASE") (progn ,@body)
                (,name () :report (lambda (,stream)
                                   (,(standard-name s "FORMAT") ,stream ,control ,@args))
                  (,(standard-name s "VALUES") nil t)))))))
  (let ((stack (condition-symbol s "*HANDLERS*")))
    (setf (gethash (standard-name s "HANDLER-BIND") (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            ;; Feature conditionals can remove all handlers around definitions.
            (if (and (cdr form) (null (second form)))
                `(progn ,@(cddr form))
                `(let ((,stack
                         (cons (list ,@(loop for (type fn) in (second form)
                                             collect `(cons ,(handler-test s type) ,fn)))
                               (,(condition-symbol s "%HANDLERS")))))
                   (declare (special ,stack))
                   ,@(cddr form))))
          (gethash (standard-name s "HANDLER-CASE") (session-macros s))
          (lambda (form env) (declare (ignore env)) (expand-handler-case s form))
          (gethash (standard-name s "IGNORE-ERRORS") (session-macros s))
          (lambda (form env)
            (declare (ignore env))
            (let ((c (gensym)))
              `(,(standard-name s "HANDLER-CASE") (progn ,@(cdr form))
                 (,(standard-name s "ERROR") (,c) (,(standard-name s "VALUES") nil ,c))))))))

;; Keep direct definitions. Flattening parent defaults before computing
;; precedence lets a shared ancestor outrank a more specific sibling.
(defstruct condition-plan parents precedence slots defaults report)

(defun class-precedence (name parents direct-parents)
  ;; Topologically order local precedence constraints. Break ties by
  ;; walking the already emitted subclasses right to left (CLHS 4.3.5).
  (let ((remaining nil) (result nil))
    (labels ((bases (class) (if (eq class name) parents (funcall direct-parents class)))
             (visit (class)
               (unless (member class remaining)
                 (push class remaining)
                 (mapc #'visit (bases class)))))
      (visit name)
      (loop while remaining do
        (let ((ready remaining))
          (dolist (class remaining)
            (setf ready (set-difference ready (bases class))))
          ;; A parent's local ordering still constrains its children
          ;; in the sort after the parent itself has been emitted.
          (dolist (class result)
            (let ((pending (remove-if-not (lambda (x) (member x remaining)) (bases class))))
              (setf ready (set-difference ready (cdr pending)))))
          (let ((next (if (null (cdr ready)) (car ready)
                          (loop for class in result
                                thereis (find-if (lambda (x) (member x ready)) (bases class))))))
            (unless next (error "Inconsistent class precedence for ~S" name))
            (push next result)
            (setf remaining (remove next remaining)))))
      (nreverse result))))

(defun condition-accessor (s class field name writer now loadp)
  ;; Readers and writers can share a generic with ordinary classes.
  (let* ((object (make-symbol "OBJECT")) (value (make-symbol "VALUE"))
         (specialized (list object class))
         (method (list (if writer (list value specialized) (list specialized))
                       (if writer
                           `(,(condition-symbol s "%SET-SLOT") ,object ',field ,value)
                           `(,(condition-symbol s "%SLOT-VALUE") ,object ',field)))))
    (when now (register-method s name method t))
    (when loadp (register-method s name method nil))))

(defun condition-slot (s class slot now loadp)
  (destructuring-bind (field &rest attrs) (if (symbolp slot) (list slot) slot)
    (unless (and (symbolp field) (evenp (length attrs)))
      (error "Malformed condition slot ~S" slot))
    (loop for (key value) on attrs by #'cddr do
      (case key
        ((:reader :writer :accessor)
         (when (or now loadp)
           (condition-accessor s class field value (eq key :writer) now loadp)
           (when (eq key :accessor)
             (condition-accessor s class field (list (standard-name s "SETF") value) t now loadp))))
        (:allocation
         (unless (eq value :instance) (error "Unsupported condition slot allocation ~S" value)))
        ((:initarg :initform :documentation :type))
        (otherwise (error "Unsupported condition slot option ~S" key))))
    (cons field (copy-list attrs))))

(defun compile-condition-forms (s plan ordinal now loadp &optional owner)
  ;; Compile nonliteral defaults and report bodies while the declaring
  ;; file's macros, specials and constants are still in scope. A subclass
  ;; in another file inherits the call, never the source expression.
  (let ((index 0))
    (labels ((helper (args body)
               (let ((name (condition-symbol
                            s (if owner
                                  ;; Independent files can have the same ordinal.
                                  (let ((home (package-name (symbol-package owner))))
                                    (format nil "%FORM-~D-~A-~A-~D" (length home) home
                                            (symbol-name owner) (incf index)))
                                  (format nil "%FORM-~D-~D" ordinal (incf index))))))
                 (install-definition s
                   (list* (standard-name s "DEFUN") name args body) now loadp)
                 name))
             (initial (form)
               (if (or (keywordp form) (eq form t) (null form)
                       (and (atom form) (not (symbolp form)))
                       (and (consp form) (eq (car form) 'quote)))
                   form
                   (list (helper nil (list form))))))
      (loop for pair on (condition-plan-defaults plan) by #'cddr
            do (setf (second pair) (initial (second pair))))
      (loop for (nil . attrs) in (condition-plan-slots plan) do
        (loop for pair on attrs by #'cddr when (eq (first pair) :initform)
              do (setf (second pair) (initial (second pair)))))
      (let ((report (condition-plan-report plan)))
        (when (consp report)
          (unless (eq (first report) 'lambda) (error "Invalid condition report ~S" report))
          (setf (condition-plan-report plan) (helper (second report) (cddr report))))))))

(defun publish-condition-class (s name parents order)
  ;; The saved compiler shares its live class table with loaded code.
  ;; Repeated loads of the same definition must retain class identity.
  (when (world-resident (session-world s))
    (let ((helpers (session-helpers s)))
      (unless (funcall (gethash (standard-name s "FIND-CLASS") helpers) name nil)
        (funcall (gethash (mop-symbol s "%DEFINE-CLASS") helpers)
                 name parents (append order (list (standard-name s "STANDARD-OBJECT") t)) nil)))))

(defun register-condition (s form loadp &optional now)
  (destructuring-bind (op name parents slots &rest options) form
    (declare (ignore op))
    (let* ((w (session-world s))
           (root (standard-name s "CONDITION"))
           (bases (or parents (unless (eq name root) (list root))))
           (publish (and loadp (not (session-native-file-p s))))
           (plans (if publish (world-condition-plans w)
                      (append (session-compile-conditions s) (world-condition-plans w))))
           (defaults (cdr (assoc :default-initargs options))))
      ;; Re-evaluating a definition refreshes the constructor, defaults
      ;; and report. Existing instances must keep their class and layout.
      (let ((old (cdr (assoc name plans))))
        (when old
          (unless (world-resident w) (error "Duplicate condition ~S" name))
          (unless (equal bases (condition-plan-parents old))
            (error "Cannot change the parents of condition ~S" name))
          (unless (equal (mapcar (lambda (x) (if (consp x) (car x) x)) slots)
                         (mapcar #'car (condition-plan-slots old)))
            (error "Cannot change the slots of condition ~S" name))))
      (unless (and (symbolp name) (evenp (length defaults))
                   (= (length slots) (length (remove-duplicates slots :key
                                             (lambda (x) (if (consp x) (car x) x)))))
                   (= (length bases) (length (remove-duplicates bases))))
        (error "Invalid condition definition ~S" name))
      (dolist (option options)
        (unless (member (car option) '(:default-initargs :report :documentation))
          (error "Unsupported condition option ~S" option)))
      (let* ((order (class-precedence
                     name bases
                     (lambda (base)
                       (condition-plan-parents
                        (or (cdr (assoc base plans))
                            (error "Unknown condition parent ~S" base))))))
             (plan (make-condition-plan
                    :parents bases :precedence order :defaults (copy-list defaults)
                    :report (second (assoc :report options)))))
        ;; Native compilation needs this plan in the current file. Only
        ;; its ordered LOAD action may publish it to other files.
        (if publish
            (setf (world-condition-plans w)
                  (acons name plan (remove name (world-condition-plans w) :key #'car)))
            (setf (session-compile-conditions s)
                  (acons name plan (remove name (session-compile-conditions s) :key #'car))))
        (when (or loadp now)
          ;; Resolve accessor specializers after publishing the class.
          (setf (condition-plan-slots plan)
                (loop for slot in slots collect (condition-slot s name slot now loadp)))
          ;; Keep compile-only default/report names disjoint from file ordinals.
          (compile-condition-forms s plan (if loadp (length plans) (- -1 (length plans)))
                                   now loadp (and (world-resident w) (symbol-package name) name)))
        (when (and loadp (session-native-file-p s))
          (let ((ctor (condition-constructor s (acons name plan plans) name (gensym))))
            (record-action s
              (list :condition
                    (list name bases order (condition-plan-slots plan)
                          (condition-plan-defaults plan) (condition-plan-report plan))
                    (cons 'lambda (cddr ctor))))))
        (when now
          (unless (session-native-file-p s)
            (publish-condition-class s name bases order))
          (let ((ctor (condition-constructor s (cons (cons name plan) plans)
                                             name (gensym "CONDITION"))))
            (setf (gethash name (session-condition-constructors s))
                  (compile-helper s (third ctor) (cdddr ctor)))))))))

(defun seed-conditions (s)
  (dolist (spec '(("CONDITION") ("SERIOUS-CONDITION" "CONDITION")
                  ("STORAGE-CONDITION" "SERIOUS-CONDITION")
                  ("ERROR" "SERIOUS-CONDITION") ("CONTROL-ERROR" "ERROR") ("WARNING") ("STYLE-WARNING" "WARNING")
                  ("ARITHMETIC-ERROR" "ERROR") ("DIVISION-BY-ZERO" "ARITHMETIC-ERROR")
                  ("FLOATING-POINT-OVERFLOW" "ARITHMETIC-ERROR")
                  ("FLOATING-POINT-UNDERFLOW" "ARITHMETIC-ERROR")
                  ("FLOATING-POINT-INEXACT" "ARITHMETIC-ERROR")
                  ("FLOATING-POINT-INVALID-OPERATION" "ARITHMETIC-ERROR")
                  ("SIMPLE-CONDITION") ("TYPE-ERROR" "ERROR") ("PACKAGE-ERROR" "ERROR") ("FILE-ERROR" "ERROR")
                  ("PARSE-ERROR" "ERROR") ("STREAM-ERROR" "ERROR") ("END-OF-FILE" "STREAM-ERROR")
                  ("READER-ERROR" "PARSE-ERROR" "STREAM-ERROR") ("PROGRAM-ERROR" "ERROR")
                  ("CELL-ERROR" "ERROR") ("UNBOUND-VARIABLE" "CELL-ERROR")
                  ("UNBOUND-SLOT" "CELL-ERROR")
                  ("UNDEFINED-FUNCTION" "CELL-ERROR") ("PRINT-NOT-READABLE" "ERROR")
                  ("SIMPLE-ERROR" "SIMPLE-CONDITION" "ERROR")
                  ("SIMPLE-WARNING" "SIMPLE-CONDITION" "WARNING")
                  ("SIMPLE-TYPE-ERROR" "SIMPLE-CONDITION" "TYPE-ERROR")))
    (let ((keys (cond ((equal (car spec) "TYPE-ERROR") '(:datum :expected-type))
                      ((equal (car spec) "ARITHMETIC-ERROR") '(:operation :operands))
                      ((equal (car spec) "PRINT-NOT-READABLE") '(:object))
                      ((equal (car spec) "STREAM-ERROR") '(:stream))
                      ((equal (car spec) "CELL-ERROR") '(:name))
                      ((equal (car spec) "UNBOUND-SLOT") '(:instance))
                      ((equal (car spec) "FILE-ERROR") '(:pathname))
                      ((equal (car spec) "PACKAGE-ERROR") '(:package))
                      ((equal (car spec) "SIMPLE-CONDITION") '(:format-control :format-arguments)))))
      (register-condition s (list nil (standard-name s (car spec))
                                  (mapcar (lambda (name) (standard-name s name)) (cdr spec))
                                  (loop for key in keys collect (list key :initarg key :initform nil))) t)))
  (let ((pkg (lookup-package (session-world s) "EGCL-EXT")))
    (when pkg
      (register-condition s
        (list nil (intern "INTERRUPT-CONDITION" pkg) (list (standard-name s "CONDITION")) nil) t)
      ;; Redefining or assigning a COMMON-LISP symbol (CLHS 11.1.2.1.2).
      (register-condition s
        (list nil (intern "PACKAGE-LOCKED-ERROR" pkg)
              (list (standard-name s "PACKAGE-ERROR") (standard-name s "SIMPLE-CONDITION")) nil) t)
      ;; Compiler diagnostics (diagnostics.lisp): NAME is the variable or
      ;; function concerned, CONTEXT a plist of where (:DEFINITION :FILE
      ;; :LINE :COLUMN :TEXT :FORM).
      (let ((slots '((:name :initarg :name :initform nil) (:context :initarg :context :initform nil))))
        (register-condition s
          (list nil (intern "COMPILER-WARNING" pkg) (list (standard-name s "SIMPLE-WARNING")) slots) t)
        (register-condition s
          (list nil (intern "COMPILER-STYLE-WARNING" pkg)
                (list (standard-name s "SIMPLE-CONDITION") (standard-name s "STYLE-WARNING")) slots) t))
      (dolist (spec '(("UNDEFINED-VARIABLE-WARNING" "COMPILER-WARNING")
                      ("ARGUMENT-COUNT-WARNING" "COMPILER-WARNING")
                      ("UNDEFINED-FUNCTION-WARNING" "COMPILER-STYLE-WARNING")
                      ("UNUSED-VARIABLE-WARNING" "COMPILER-STYLE-WARNING")
                      ("IGNORED-VARIABLE-WARNING" "COMPILER-STYLE-WARNING")))
        (register-condition s
          (list nil (intern (first spec) pkg) (list (intern (second spec) pkg)) nil) t))))
  (let ((pkg (lookup-package (session-world s) "EGCL-FIBER")))
    (when pkg
      (register-condition s
        (list nil (intern "FIBER-STILL-RUNNING" pkg) (list (standard-name s "ERROR")) nil) t)
      (register-condition s
        (list nil (intern "FIBER-CANCELLED" pkg) (list (standard-name s "ERROR")) nil) t)
      (register-condition s
        (list nil (intern "FIBER-ERROR" pkg) (list (standard-name s "ERROR"))
              '((:fiber :initarg :fiber :initform nil) (:cause :initarg :cause :initform nil))) t))))

(defun condition-constructor (s plans name ctor)
  (let* ((classes (condition-plan-precedence (cdr (assoc name plans))))
         (order (loop for class in classes collect (cdr (assoc class plans))))
         (slots (loop for plan in order append (condition-plan-slots plan)))
         (fields (remove-duplicates (mapcar #'car slots) :from-end t))
         (defaults (loop for plan in order append (condition-plan-defaults plan)))
         (report (some #'condition-plan-report order))
         (args (gensym)) (aliases nil)
         (absent (list 'quote (condition-symbol s "%UNBOUND")))
         (keys (remove-duplicates
                (append (loop for (key) on defaults by #'cddr collect key)
                        (loop for (nil . attrs) in slots append
                          (loop for (option key) on attrs by #'cddr
                                when (eq option :initarg) collect key))) :from-end t))
         ;; Bind each initarg once even if it initializes several slots.
         (params (loop for key in keys collect
                   (list (list key (gensym)) (getf defaults key absent)))))
    (labels ((param (key) (second (car (assoc key params :key #'car))))
             (value (field)
               (let* ((attrs (loop for (slot . attributes) in slots
                                   when (eq slot field) append attributes))
                      (init (getf attrs :initform absent))
                      (names (remove-duplicates
                              (loop for (option key) on attrs by #'cddr
                                    when (eq option :initarg) collect key))))
                 (cond ((null names) init)
                       ((null (cdr names))
                        (let ((var (param (car names))))
                          `(if (eq ,var ,absent) ,init ,var)))
                       (t
                        ;; Explicit aliases compete in caller order. Only
                        ;; when none occur can the first default win.
                        (setf aliases t)
                        (let ((cell (gensym))
                              (default (loop for (key) on defaults by #'cddr
                                             when (member key names) return (param key))))
                          `(let ((,cell (,(condition-symbol s "%ARGUMENT") ,args ',names)))
                             (if ,cell (car ,cell) ,(or default init)))))))))
      (let ((values (loop for field in fields append (list (list 'quote field) (value field)))))
        `(,(standard-name s "DEFUN") ,ctor (,@(when aliases `(&rest ,args)) &key ,@params)
           (,(condition-symbol s "%NEW") ',classes (,(standard-name s "VECTOR") ,@values)
            ,(if (and report (symbolp report)) (list 'function report) report)))))))

(defun emit-condition-constructors (s)
  (let* ((type (gensym)) (args (gensym)) (def (standard-name s "DEFUN"))
        (plans (world-condition-plans (session-world s)))
        ;; Not a condition type: a TYPE-ERROR the caller can handle,
        ;; not an unhandled runtime failure. TYPE-ERROR is in PLANS.
        (dispatch `(,(standard-name s "ERROR") ',(standard-name s "TYPE-ERROR")
                    :datum ,type :expected-type ',(standard-name s "CONDITION"))))
    (loop for (name) in (reverse plans)
          for index from 0
          for ctor = (condition-symbol s (format nil "%CONDITION-~D" index))
          do (install-definition s (condition-constructor s plans name ctor) nil t)
             (setf dispatch `(if (eq ,type ',name)
                                 (,(standard-name s "APPLY") (function ,ctor) ,args)
                                 ,dispatch)))
    (install-definition s `(,def ,(condition-symbol s "%MAKE-CONDITION") (,type &rest ,args)
                             ,dispatch) nil t)
    (install-definition s
      `(,def ,(condition-symbol s "%CONDITION-NAMES") () ',(mapcar #'car plans))
      nil t)))
