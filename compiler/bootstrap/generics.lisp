;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

;; Each source session compiles its own method bodies. Only the linked
;; unit knows the complete set of methods and their final precedence.
;; Both the compiler and the resident native entry use this same traced
;; pair of methods and (signature . argument-precedence-order).
;; LAMBDA-LIST is what GENERIC-FUNCTION-LAMBDA-LIST reports: DEFGENERIC's,
;; or one derived from the first method (AMOP, ENSURE-GENERIC-FUNCTION).
(defstruct generic-plan name arity state lambda-list)

;;; A generic function lambda list from a method's: the required names,
;;; optional names, &REST, and &KEY without its keys (AMOP 5.4).
(defun method-generic-lambda-list (lambda-list)
  (let ((out nil) (section :required))
    (dolist (item lambda-list (nreverse out))
      (cond ((eq item '&aux) (return (nreverse out)))
            ((member item '(&optional &rest &body))
             (setf section item) (push (if (eq item '&body) '&rest item) out))
            ((eq item '&key) (setf section item) (push item out))
            ((eq item '&allow-other-keys) (push item out))
            ((eq section '&key))
            (t (push (if (consp item) (first item) item) out))))))

;;; Tell the running image a generic's lambda list, so MOP readers see it.
;;; A DERIVED one, from a method, never replaces one already known.
(defun note-generic-lambda-list (s plan lambda-list &optional derived)
  (unless (and derived (generic-plan-lambda-list plan))
    (setf (generic-plan-lambda-list plan) lambda-list))
  (note-image-lambda-list s (generic-plan-name plan) lambda-list derived))

(defun note-image-lambda-list (s name lambda-list derived)
  (let ((note (and (session-function-publisher s)
                   (gethash (mop-symbol s "%NOTE-GENERIC-LAMBDA-LIST") (session-helpers s)))))
    (when note (funcall note name lambda-list derived))))

;;; A standard generic's lambda list is not one of its methods'.
(defun standard-generic-name-p (s name)
  (let ((base (if (consp name) (second name) name)))
    (and (symbolp base) (eq (symbol-package base) (world-cl-package (session-world s))))))

(defun generic-plan-methods (plan) (car (generic-plan-state plan)))
(defun generic-plan-signature (plan) (car (cdr (generic-plan-state plan))))
(defun generic-plan-order (plan) (cdr (cdr (generic-plan-state plan))))

(defun mop-symbol (s name)
  (intern name (world-mop-package (session-world s))))

(defun required-parameters (parameters)
  (loop for parameter in parameters
        until (member parameter lambda-list-keywords)
        collect parameter))

;; The fourth signature field names a non-standard method combination.
;; It travels with the signature through cold images and native FASLs.
;; Signature = (optional-count tail-kind keyword-names [order [metadata]]).
;; A fifth field carries MOP metadata through the same paths: declarations
;; on a generic, or the unspecialized lambda list on a method. Dispatch
;; and congruence checks do not inspect this field.
(defun generic-signature (tail)
  (let ((optional 0) (kind nil) (keys nil))
    (when (eq (car tail) '&optional)
      (pop tail)
      (loop while (and tail (not (member (car tail) lambda-list-keywords)))
            do (pop tail) (incf optional)))
    (when (eq (car tail) '&rest)
      (pop tail)
      (unless (and tail (symbolp (car tail)) (not (member (car tail) lambda-list-keywords)))
        (error "Missing rest variable"))
      (pop tail)
      (setf kind :rest))
    (when (eq (car tail) '&key)
      (pop tail)
      (setf kind :key)
      (loop while (and tail (not (member (car tail) lambda-list-keywords))) do
        (let* ((spec (pop tail)) (head (if (consp spec) (car spec) spec)))
          (push (if (consp head) (car head) (intern (symbol-name head) :keyword)) keys)))
      (when (eq (car tail) '&allow-other-keys)
        (pop tail)
        (setf kind :allow)))
    (when (and tail (not (eq (car tail) '&aux))) (error "Invalid method parameters"))
    (list optional kind (nreverse keys))))

(defun signature-with-metadata (signature data)
  (if data
      (list (first signature) (second signature) (third signature) (fourth signature) data)
      signature))

(defun check-method-signature (name generic method)
  (unless (and (= (first generic) (first method))
               (eq (null (second generic)) (null (second method)))
               (or (member (second method) '(:rest :allow))
                   (every (lambda (key) (member key (third method))) (third generic))))
    (error "Incongruent method lambda list for ~S" name)))

;; The compiler and the loaded file may see different definitions. Keep
;; one mutable plan per compile-time generic so saved function objects
;; and recursive calls observe subsequent method replacements.
(defun guarded-primary-call (s name state profile receiver other)
  ;; Method and class objects stay in traced literals in the owner.
  ;; Only the access operations cross the compiler worker boundary.
  (let ((fn (gensym)) (p (gensym)) (class (gensym))
        (slow (mop-symbol s (if other "%DISPATCH-TWO" "%DISPATCH-ONE")))
        (args (if other (list receiver other) (list receiver))))
    ;; A same-session COMPILE-FILE plan can already hold functions.
    ;; Keep that live literal outside AND's portable expansion check.
    ;; Each cache line is an immutable #(class function offset methods),
    ;; read with one load. Validate its class and method list, then use
    ;; only that line's function and offset.
    (let* ((line (gensym)) (other-line (gensym)) (methods (gensym))
           (offset (gensym)) (live (gensym)) (value (gensym))
           (native (eq egcl.abi::*machine-target* :x64))
           (binding `(,class ,(if native
                                  `(,*instance-field* :class-or-nil ,receiver)
                                  `(when (,*instance-field* nil ,receiver)
                                     (,*instance-field* 0 ,receiver)))))
           (probe (if native
                      `(,*instance-field* :primary-line ,p ,class ,methods)
                      `(let ((,line (svref ,p 11)))
                         (if (and ,line (eq ,class (svref ,line 0)) (eq ,methods (svref ,line 3)))
                             (progn (incf (svref ,p 7)) ,line)
                             (let ((,other-line (svref ,p 12)))
                               (when (and ,other-line ,class (eq ,class (svref ,other-line 0))
                                          (eq ,methods (svref ,other-line 3)))
                                 (incf (svref ,p 8))
                                 ,other-line)))))))
      ;; Only the unary miss path can reuse the class. Keep its lifetime
      ;; inside the guard for binary calls.
      `(let* ((,p ',profile) (,live ',state) (,methods (car ,live))
              ,@(unless other (list binding))
              (,line ,(if other `(let (,binding) ,probe) probe)))
         (if ,line
             (let ((,fn (svref ,line 1)))
               ,@(unless native `((incf (svref ,p 1))))
               ,(if other
                    `(funcall ,fn nil ,@args)
                    `(let ((,offset (svref ,line 2)))
                       (if ,offset
                           (let ((,value (svref (,*instance-field* 1 ,receiver) ,offset)))
                             (if (eq ,value ',(condition-symbol s "%UNBOUND"))
                                 (funcall ,fn nil ,receiver) ,value))
                           (funcall ,fn nil ,receiver)))))
             (,slow ',name ,live ,@args ,p ,@(unless other (list class))))))))

(defun live-generic-entry (s plan profile)
  ;; Redefinition can change the arity of a methodless generic. Saved
  ;; function objects still call this entry, so check the live order
  ;; before using the primary cache for the original arity.
  (let* ((name (generic-plan-name plan)) (state (generic-plan-state plan))
         (dispatch (mop-symbol s "%DISPATCH")) (tail (gensym))
         (a (gensym)) (b (gensym)) (ap (gensym)) (bp (gensym)))
    (case (generic-plan-arity plan)
      ;; Keep a supplied second argument in its own home. A generic
      ;; with one required argument may accept it as an optional value.
      (1 `(lambda (&optional (,a nil ,ap) (,b nil ,bp) &rest ,tail)
            (if ,bp
                (if ,tail
                    (,dispatch ',name ',state (list* ,a ,b ,tail) ',profile)
                    (,(mop-symbol s "%DISPATCH-OPTIONAL") ',name ',state ,a ,b ',profile))
                (if (and ,ap (cddr ',state) (null (cdddr ',state)))
                    ,(guarded-primary-call s name state profile a nil)
                    (,dispatch ',name ',state (if ,ap (list ,a) nil) ',profile)))))
      (2 `(lambda (&optional (,a nil ,ap) (,b nil ,bp) &rest ,tail)
            (if ,bp
                (if (and (null ,tail) (cdddr ',state) (null (cddddr ',state)))
                    ,(guarded-primary-call s name state profile a b)
                    (,dispatch ',name ',state (list* ,a ,b ,tail) ',profile))
                (,dispatch ',name ',state (if ,ap (list ,a) nil) ',profile))))
      (t `(lambda (&rest ,tail) (,dispatch ',name ',state ,tail ',profile))))))

(defun install-helper-generic (s plan)
  (let* ((name (generic-plan-name plan))
         (state (generic-plan-state plan))
         (dispatch (mop-symbol s "%DISPATCH"))
         (publish (session-function-publisher s)))
    (if publish
        ;; Application function cells require an immutable native entry.
        ;; Its literal pool roots the live plan across method replacement.
        (let* ((profile (funcall (gethash (mop-symbol s "%ENSURE-RECEIVER-PROFILE")
                                          (session-helpers s)) name))
               (entry (funcall (session-generic-installer s) s plan profile)))
          (funcall publish s name entry)
          (funcall (gethash (mop-symbol s "%REGISTER-GENERIC") (session-helpers s))
                   entry state name))
        (let* ((invoke (gethash dispatch (session-helpers s)))
               (link (gethash name (session-helper-links s)))
               (fn (lambda (&rest args)
                     (funcall invoke name state args nil))))
          (setf (gethash name (session-helpers s)) fn)
          (when link (setf (car link) fn))))
    (setf (gethash name (session-helper-generics s)) plan)))

(defun resident-generic-plan (s name)
  ;; Adopt the linked entry's mutable state. Replacing the callable would
  ;; strand captured functions and discard the linked methods. COMPILE-FILE
  ;; adopts it too: a method defined at compile time belongs to the live
  ;; generic, and a separate plan would shadow that generic for every
  ;; later DEFMETHOD in the image (ironclad's compile-time MAKE-LOAD-FORM
  ;; methods did).
  (when (world-resident (session-world s))
    (let* ((fn (handler-case (fdefinition name) (undefined-function () nil)))
           (reader (gethash (mop-symbol s "%GENERIC-STATE") (session-helpers s)))
           (state (and fn reader (funcall reader fn))))
      (when state
        (setf (gethash name (session-helper-generics s))
              (make-generic-plan :name name :arity (length (cddr state)) :state state))))))

(defun check-combination-qualifier (name signature qualifier)
  ;; A user-defined or built-in combination checks qualifiers itself.
  (unless (or (eq qualifier :around) (consp (fourth signature))
              (if (fourth signature) (eq qualifier 'append)
                  (member qualifier '(:primary :before :after))))
    (error "Incompatible method qualifier ~S for ~S" qualifier name)))

;; The method class travels with the generic signature through native
;; FASLs. Field six is reserved for :UNSPECIFIED on implicit generics.
(defun signature-with-method-class (signature class)
  (if class
      (list (first signature) (second signature) (third signature)
            (fourth signature) (fifth signature) (sixth signature) class)
      signature))

(defun ensure-generic-plan (s name args signature explicit early)
  ;; Validate after preceding DEFCLASS actions have run, before publishing
  ;; the generic or replacing any of its methods.
  #+egcl
  (when (and explicit early (session-function-publisher s) (seventh signature)
             (not (subtypep (seventh signature) 'standard-method)))
    (definition-error s "Not a STANDARD-METHOD subclass: ~S" (seventh signature)))
  (let* ((w (session-world s))
         (plan (if early (or (gethash name (session-helper-generics s))
                             (resident-generic-plan s name))
                   (find name (world-generics w) :key #'generic-plan-name :test #'equal))))
    (unless plan
      ;; An implicit generic inherits arity but no method-specific keys.
      (let ((initial (list (first signature)
                           (if (eq (second signature) :allow) :key (second signature)) nil))
            (order (loop for i below (length args) collect i)))
        (setf plan (make-generic-plan :name name :arity (length args)
                                      :state (list* nil initial order))))
      (if early (install-helper-generic s plan) (push plan (world-generics w))))
    ;; COMPILE-FILE may have made the plan at compile time, as a session
    ;; helper without a global function. Loading the FASL in the same
    ;; session publishes it then, keeping its methods.
    (when (and early (session-function-publisher s)
               (not (handler-case (fdefinition name) (undefined-function () nil))))
      (install-helper-generic s plan))
    ;; ENSURE-GENERIC-FUNCTION without :LAMBDA-LIST leaves the first
    ;; method to determine the calling convention.
    (when (and (not explicit) (eq (sixth (generic-plan-signature plan)) :unspecified))
      (setf (generic-plan-arity plan) (length args)
            (cdr (generic-plan-state plan))
            (cons (signature-with-method-class
                   (list (first signature) (if (eq (second signature) :allow) :key (second signature)) nil)
                   (seventh (generic-plan-signature plan)))
                  (loop for i below (length args) collect i))))
    ;; Only DEFGENERIC withdraws its previous inline methods. A later
    ;; DEFMETHOD on the same specializers has its own unmarked row.
    ;; Validate the survivors before publishing a fresh cache identity.
    (let ((rows (generic-plan-methods plan)))
      (when (eq explicit :defgeneric)
        (setf rows (remove-if (lambda (row) (eq (sixth (fourth row)) :defgeneric)) rows)))
      (unless (or (= (generic-plan-arity plan) (length args)) (and explicit (null rows)))
        (error "Incongruent method lambda list for ~S" name))
      (if explicit
          (progn
            (dolist (row rows)
              (check-combination-qualifier name signature (first row))
              (check-method-signature name signature (fourth row)))
            (when (and (not (seventh signature)) (seventh (generic-plan-signature plan)))
              (setf signature (signature-with-method-class signature (seventh (generic-plan-signature plan)))))
            (setf (generic-plan-arity plan) (length args)
                  (second (generic-plan-state plan)) signature)
            (when (eq explicit :defgeneric)
              (setf (car (generic-plan-state plan)) (copy-list rows))))
          (check-method-signature name (generic-plan-signature plan) signature)))
    (unless early (setf (gethash name (session-functions s)) t))
    plan))

;;; A DEFMETHOD may name a specializer by the class itself, as
;;; #.(CLASS-OF X) does (SBCL accepts it; serapeum relies on it). Use the
;;; class's proper name, the class FIND-CLASS returns for it. An anonymous
;;; class has no name the method could be compiled against.
(defun method-class-specializers (form)
  (destructuring-bind (op name &rest tail) form
    (let* ((qualifiers (loop while (and tail (atom (car tail))) collect (pop tail)))
           (lambda-list (pop tail)))
      (flet ((named (spec)
               (if (or (symbolp spec) (consp spec))
                   spec
                   (let ((class-name (ignore-errors (class-name spec))))
                     (unless (and class-name (symbolp class-name)
                                  (eq (find-class class-name nil) spec))
                       (error "Unsupported class specializer ~S" spec))
                     class-name))))
        (if (and (listp lambda-list)
                 (some (lambda (p) (and (consp p) (consp (cdr p)) (not (named-specializer-p (second p)))))
                       (required-parameters lambda-list)))
            (list* op name
                   (append qualifiers
                           (list (let ((required t))
                                   (mapcar (lambda (p)
                                             (when (member p lambda-list-keywords) (setf required nil))
                                             (if (and required (consp p) (consp (cdr p)))
                                                 (list (first p) (named (second p)))
                                                 p))
                                           lambda-list)))
                           tail))
            form)))))

(defun named-specializer-p (spec) (or (symbolp spec) (consp spec)))

(defun load-time-eql-method (s form)
  "A DEFMETHOD with an EQL specializer form that is not constant, compiled
to a file: the form is evaluated when the DEFMETHOD is (CLHS 7.6.2), at
load time, and its value, which need not be externalizable, specializes
a method defined through EVAL. A top-level DEFMETHOD has no lexical
environment to lose. NIL for any other method."
  (destructuring-bind (op name &rest tail) form
    (let* ((qualifiers (loop while (and tail (atom (car tail))) collect (pop tail)))
           (lambda-list (pop tail))
           (required t) (deferred nil)
           (items (and (listp lambda-list)
                       (mapcar (lambda (p)
                                 (when (member p lambda-list-keywords) (setf required nil))
                                 (if (and required (consp p) (consp (cdr p)) (consp (second p))
                                          (eq (car (second p)) 'eql) (= (length (second p)) 2)
                                          (not (known-constant-p s (second (second p)))))
                                     (progn (setf deferred t)
                                            `(list ',(first p)
                                                   (list 'eql (list 'quote ,(second (second p))))))
                                     `',p))
                               lambda-list))))
      (when deferred
        `(,(standard-name s "EVAL")
          (list* ',op ',name ,@(mapcar (lambda (q) `',q) qualifiers)
                 (list ,@items) ',tail))))))

(defun method-specializer (s spec &optional defer)
  (cond ((and (consp spec) (eq (car spec) 'eql) (= (length spec) 2))
         (let ((form (second spec)))
           (unless (known-constant-p s form)
             (unless (session-function-publisher s)
               (error "Nonconstant EQL specializer ~S" form))
             (return-from method-specializer
               (list 'eql (funcall (compile-helper s nil (list form) *source-environment*)))))
           (list 'eql (cond ((consp form) (second form))
                            ((symbolp form) (gethash form (session-constants s) form))
                            (t form)))))
        ((or (eq spec t) (eq spec (standard-name s "STANDARD-OBJECT"))
             (assoc spec (world-class-plans (session-world s)))
             (assoc spec (world-condition-plans (session-world s)))
             (assoc spec (session-compile-conditions s))
             ;; Dispatch finds structures through the run-time registry.
             (and (symbolp spec) (gethash spec (session-layouts s)))
             (and (session-function-publisher s) (symbolp spec) (find-class spec nil))
             ;; COMPILE-FILE has no publisher, but a class in the running
             ;; image, such as an ASDF operation, is still a specializer.
             (and (symbolp spec) (image-class-plan s spec))
             (member spec (mapcar (lambda (name) (standard-name s name))
                                   '("SYMBOL" "NULL" "CONS" "LIST" "STRING" "CHARACTER"
                                     "METHOD" "STANDARD-METHOD" "METHOD-COMBINATION"
                                     "GENERIC-FUNCTION" "STANDARD-GENERIC-FUNCTION"
                                     "STREAM" "PATHNAME" "READTABLE" "INTEGER" "FUNCTION" "VECTOR" "SIMPLE-VECTOR"
                                     "RESTART"))))
         spec)
        ;; A preceding DEFCLASS can create a forward-referenced class
        ;; when loaded. Check unresolved names just before LOAD installs
        ;; the method, keeping the method body compiled as usual.
        ((and defer (symbolp spec))
         (record-action s (list :initialize `(,(standard-name s "FIND-CLASS") ',spec)))
         spec)
        (t (error "Unsupported class specializer ~S" spec))))

;;; The context of a method body: (NEXT NAME QUALIFIER SPECS ARGUMENTS
;;; SPREAD), or just NEXT. Without a next method, CALL-NEXT-METHOD calls
;;; NO-NEXT-METHOD with the generic function and method that NAME,
;;; QUALIFIER and SPECS identify, and the replacement arguments or else
;;; the list the form ARGUMENTS makes: the required ARGS, and the &REST
;;; list if EXTRA, the rest of the lambda list, starts with one.
;;; A method with only required parameters (no EXTRA) passes its
;;; arguments, the variables SPREAD, to the next method without consing:
;;; its generic may give it a prebuilt next-method object, which holds no
;;; arguments. SPREAD are copies of ARGS when the body may assign them.
(defun method-context (s next name qualifier specs args extra &optional spread)
  (list next name qualifier (when (every #'symbolp specs) specs)
        (cond ((eq (car extra) '&rest) `(,(standard-name s "LIST*") ,@args ,(second extra)))
              (extra `(,(standard-name s "LIST") ,@args))
              (t `(,(standard-name s "LIST") ,@(or spread args))))
        (unless extra (or spread args))))

;;; Copies of the required ARGS for a method with only required
;;; parameters whose body FORMS may assign one, or NIL.
(defun method-originals (args extra forms)
  (unless extra
    (labels ((mentions (x) (cond ((symbolp x) (member x args))
                                 ((consp x) (or (mentions (car x)) (mentions (cdr x))))))
             (assigns (x)
               (and (consp x)
                    (or (and (symbolp (car x))
                             (member (symbol-name (car x))
                                     '("LET" "LET*" "LAMBDA" "FLET" "LABELS" "MULTIPLE-VALUE-BIND"
                                       "DESTRUCTURING-BIND" "DOLIST" "DOTIMES" "LOOP"
                                       "SETQ" "SETF" "PSETQ" "PSETF" "INCF" "DECF" "PUSH" "POP"
                                       "PUSHNEW" "ROTATEF" "SHIFTF" "MULTIPLE-VALUE-SETQ" "REMF")
                                     :test #'string=)
                             (mentions (cdr x)))
                        (assigns (car x)) (assigns (cdr x))))))
      (when (assigns forms)
        (loop for arg in args collect (gensym "ORIGINAL"))))))

;;; FORMS, which reach ORIGINALS: copies of ARGS on entry.
(defun bind-originals (originals args forms)
  (if originals
      `((let ,(mapcar #'list originals args) (declare (ignorable ,@originals)) ,@forms))
      forms))

;;; The call of the next method NEXT with the arguments SPREAD.
(defun spread-next-call (s next spread)
  (case (length spread)
    (1 `(,(mop-symbol s "%CALL-NEXT-1") ,next ,@spread))
    (2 `(,(mop-symbol s "%CALL-NEXT-2") ,next ,@spread))
    (3 `(,(mop-symbol s "%CALL-NEXT-3") ,next ,@spread))
    (t `(,(mop-symbol s "%CALL-NEXT-ARGS") ,next ,@spread))))

(defun method-environment (s next &optional (outer *source-environment*))
  ;; The continuation is lexical. A nested closure can retain it after
  ;; the original method returns, including across another generic call.
  (let* ((env (copy-environment (checked-environment s outer)))
         (args (gensym "REPLACEMENT"))
         (context (when (consp next) (list 'quote (subseq next 1 4))))
         (required (when (consp next) (fifth next)))
         (spread (when (consp next) (sixth next)))
         (missing (mop-symbol s "%MISSING-NEXT-METHOD")))
    (when (consp next) (setf next (car next)))
    ;; Direct calls expand below. Only FUNCTION references need to
    ;; materialize a closure over the next-method continuation.
    (push (list (standard-name s "CALL-NEXT-METHOD")
                `(lambda (&rest ,args)
                   (if ,next
                       ,(if spread
                            `(if ,args
                                 (,(standard-name s "APPLY") (function ,(mop-symbol s "%CALL-NEXT"))
                                  ,next ,args)
                                 ,(spread-next-call s next spread))
                            `(,(standard-name s "FUNCALL") ,next ,args))
                       ,(if context
                            `(,(standard-name s "APPLY") (function ,missing) ,context
                              (if ,args ,args ,required))
                            `(,(standard-name s "ERROR") "No next method")))))
          (environment-local-functions env))
    (push (list (standard-name s "NEXT-METHOD-P") `(lambda () (not (not ,next))))
          (environment-local-functions env))
    (push (cons (standard-name s "CALL-NEXT-METHOD")
                (lambda (form environment)
                  (declare (ignore environment))
                  (if (null context)
                      (list* (mop-symbol s "%CALL-NEXT") next (cdr form))
                      (let ((temps (loop for x in (cdr form) collect (gensym "ARG"))))
                        `(let ,(mapcar #'list temps (cdr form))
                           (if ,next
                               ,(if (and spread (null temps))
                                    (spread-next-call s next spread)
                                    `(,(mop-symbol s "%CALL-NEXT") ,next ,@temps))
                               ,(if temps
                                    `(,missing ,context ,@temps)
                                    `(,(standard-name s "APPLY") (function ,missing) ,context
                                      ,required))))))))
          (environment-macros env))
    (push (cons (standard-name s "NEXT-METHOD-P")
                (lambda (form environment)
                  (declare (ignore environment))
                  (when (cdr form) (definition-error s "NEXT-METHOD-P expects no arguments"))
                  `(not (not ,next))))
          (environment-macros env))
    env))

#+egcl
(defun method-ignores-next-p (core)
  ;; Method bodies receive the continuation in argument home zero.
  ;; Inspect lowered operands so macros, default forms and captures in
  ;; nested functions all count. Unknown bodies keep their continuation.
  (and core (plusp (core-function-arity core))
       (not (loop for op in (core-function-operations core)
                  thereis (member 0 (egcl.abi::decode-operands
                                     (egcl.abi::core-contract (second op))
                                     (cddr op) (core-function-homes core)))))))

#+egcl
(defun supplied-primary-forwarder (fn)
  ;; With the optional argument supplied, the count branch must skip
  ;; the entire default form and forward both inputs unchanged.
  (multiple-value-bind (core pools) (loaded-core fn)
    (when (and core (eql 2 (core-function-minimum core))
               (= 4 (core-function-arity core)) (not (core-function-rest-p core)))
      (let* ((ops (core-function-operations core))
             (count (first ops)) (test (second ops))
             (tail (member (fifth test) (cddr ops)
                           :test (lambda (label op) (and (eq (second op) :label)
                                                         (eq (third op) label)))))
             (move (second tail)) (call (third tail)))
        (when (and (eq (second count) :constant) (eql (fourth count) 3)
                   (> (third count) 3) (eq (second test) :branch-eq)
                   (eql (third test) (third count)) (eql (fourth test) 3)
                   (eq (second move) :copy) (> (third move) 3) (eql (fourth move) 1)
                   (eq (second call) :forward-call)
                   (equal (cddddr call) (list (third move) 2))
                   (not (member (first call) (core-function-notinline core))))
          (let ((link (aref (aref pools 0) (fourth call))))
            (when (and (simple-vector-p link) (= (length link) 3)
                       (null (svref link 1)) (symbolp (svref link 0))
                       (not (egcl-prim:pinned-symbol-index (svref link 0))))
              (svref link 0))))))))

(defun install-method-row (s plan qualifier body specs signature early
                           &optional reader fields ignores-next)
  (check-combination-qualifier (generic-plan-name plan) (generic-plan-signature plan) qualifier)
  ;; Standalone APPEND methods must not replace a working method with
  ;; an invalid one. Inline descriptions are checked together at dispatch.
  (let ((combination (fourth (generic-plan-signature plan))))
    (when (and (consp combination) (eq (second combination) 'append)
               (not (eq (sixth signature) :defgeneric))
               (not (member qualifier '(:around append))))
      (error "Incompatible method qualifier ~S for ~S" qualifier (generic-plan-name plan))))
  ;; Qualifiers and ordered specializers identify a method. Keep the
  ;; private body identity distinct even when replacing a prior method.
  (let ((method (when (and early (session-function-publisher s))
                  (funcall (gethash (mop-symbol s "%METHOD-OBJECT") (session-helpers s))
                           qualifier body specs signature (seventh (generic-plan-signature plan))))))
    (setf (car (generic-plan-state plan))
          (cons (list* qualifier body specs signature
                       (cond (ignores-next
                              (list method reader fields t
                                    #+egcl (when (and early (plusp (first signature)))
                                             (supplied-primary-forwarder body))))
                             (fields (list method reader fields))
                             (method (if reader (list method reader) (list method)))))
                (remove-if (lambda (row) (and (equal qualifier (first row))
                                              (every (lambda (a b)
                                                       (or (eq a b)
                                                           (and (consp a) (consp b)
                                                                (eql (second a) (second b)))))
                                                     specs (third row))))
                           (generic-plan-methods plan))))
    ;; A method on SHARED-INITIALIZE or UPDATE-INSTANCE-FOR-REDEFINED-CLASS
    ;; retires reader offsets cached for redefined classes.
    (when (and early (session-function-publisher s))
      (let ((note (gethash (mop-symbol s "%NOTE-UPDATE-METHODS") (session-helpers s))))
        (when note (funcall note (generic-plan-state plan)))))
    method))

(defun register-method (s name tail early &optional reader inline-method)
  (let* ((qualifier (pop-method-qualifiers tail))
         (tail (nthcdr (qualifier-count tail) tail))
         (lambda-list (pop tail))
         (parameters (required-parameters lambda-list))
         (extra (nthcdr (length parameters) lambda-list))
         (signature (generic-signature extra))
         ;; CLHS 7.6.4 checks keys once at dispatch. Preserve the actual
         ;; argument list for &REST, including any :ALLOW-OTHER-KEYS pair.
         (bindings (if (eq (second signature) :key)
                       (let ((aux (member '&aux extra)))
                         (append (ldiff extra aux) '(&allow-other-keys) aux))
                       extra))
         (args (loop for p in parameters collect (if (consp p) (first p) p)))
         ;; Ownership travels with the signature through native FASLs.
         (signature (if inline-method
                        (append signature (list nil (append args extra) :defgeneric))
                        (signature-with-metadata signature (append args extra))))
         (plan (ensure-generic-plan s name args signature nil early))
         (specs (progn
                  (unless (or (generic-plan-lambda-list plan) (standard-generic-name-p s name))
                    (let ((derived (method-generic-lambda-list lambda-list)))
                      (note-generic-lambda-list s plan derived t)
                      ;; A compiled file carries just the lambda list: no
                      ;; signature, so loading it leaves the generic's alone.
                      (when (and (not early) (session-native-file-p s))
                        (record-action s (list :generic (list name nil nil derived))))))
                  (loop for p in parameters
                      collect (if (consp p)
                                  (destructuring-bind (var type) p
                                    (declare (ignore var))
                                    (method-specializer s type (and (not early) (session-native-file-p s))))
                                  t))))
         (w (session-world s))
         (body nil) (fields nil) (ignores-next nil)
         (next (gensym))
         (originals (method-originals args extra tail))
         (*source-environment*
           (method-environment s (method-context s next name qualifier specs args extra originals))))
    (unless (or (consp (fourth (generic-plan-signature plan)))
                (member qualifier '(:primary :before :after :around append)))
      (error "Unsupported method qualifier ~S" qualifier))
    (setf tail (definition-body tail))
    (let ((decls (loop while (and (consp (car tail)) (eq (caar tail) 'declare))
                       collect (pop tail))))
      (let ((params (list* next (append args bindings)))
            (forms (append decls
                           (bind-originals originals args
                                           (list (list* (standard-name s "BLOCK")
                                                        (if (consp name) (second name) name) tail))))))
        (when (and (not early) (session-native-file-p s))
          ;; Keep the lexical next-method continuation in scope while
          ;; emitting the native body. LOAD attaches it to the live plan.
          (record-action s (list (if reader :reader-method :method)
                                 (list* name qualifier specs signature (when reader (list reader)))
                                 (list* 'lambda params forms)))
          (return-from register-method nil))
        (if early
            (if (and (world-resident w)
                     (eq qualifier :primary) (not reader)
                     (member (length specs) '(1 2)))
                ;; Check default forms and nested captures in the lowered
                ;; body too. Only fixed arity bodies can be inline targets.
                (multiple-value-setq (body fields ignores-next)
                  (funcall (session-helper-installer s) s (list* 'lambda params forms)
                           *source-environment* nil nil nil (if extra :method-proof :method)))
                (setf body (compile-helper s params forms *source-environment*)))
            (progn
              (setf body (mop-symbol s (format nil "%METHOD-~D" (incf (world-method-count w)))))
              (install-definition s (list* (standard-name s "DEFUN") body params forms) nil t)))))
    (install-method-row s plan qualifier body specs signature early reader fields ignores-next)))

;;; Attach a method closure to the live plan, as loading a FASL does.
#+egcl
(defun add-nested-method (name qualifier specs signature body)
  (let ((s (resident-session)))
    ;; A preceding DEFCLASS in the same body runs before this method,
    ;; but its class need not exist while the body is being compiled.
    (dolist (spec specs)
      (when (symbolp spec) (method-specializer s spec)))
    (let ((plan (ensure-generic-plan s name specs signature nil t)))
      (install-method-row s plan qualifier body specs signature t))))

(defun nested-method-form (s form)
  ;; A DEFMETHOD that is not a top-level form, such as one closing over
  ;; LET bindings, adds its method when evaluated in a running image. The
  ;; body takes the next-method continuation first, as compiled methods do.
  (destructuring-bind (op name &rest tail) form
    (declare (ignore op))
    (let* ((qualifier (pop-method-qualifiers tail))
           (tail (nthcdr (qualifier-count tail) tail))
           (lambda-list (pop tail))
           (parameters (required-parameters lambda-list))
           (extra (nthcdr (length parameters) lambda-list))
           (signature (generic-signature extra))
           (bindings (if (eq (second signature) :key)
                         (let ((aux (member '&aux extra)))
                           (append (ldiff extra aux) '(&allow-other-keys) aux))
                         extra))
           (args (loop for p in parameters collect (if (consp p) (first p) p)))
           (specs (loop for p in parameters
                        for spec = (if (consp p) (second p) t)
                        collect (if (and (consp spec) (eq (car spec) 'eql) (= (length spec) 2))
                                    spec
                                    (if (symbolp spec) spec (method-specializer s spec)))))
           (next (gensym "NEXT"))
           (originals (method-originals args extra tail)))
      ;; Adding the method checks QUALIFIER against the combination.
      (setf tail (definition-body tail))
      (let ((decls (loop while (and (consp (car tail)) (eq (caar tail) 'declare))
                         collect (pop tail))))
        `(,(intern "ADD-NESTED-METHOD" (lookup-package (session-world s) "EGCL.XC"))
          ',name ',qualifier
          ;; Evaluate EQL forms once in the enclosing lexical environment,
          ;; before introducing the identically named method parameters.
          (list ,@(loop for spec in specs
                        collect (if (consp spec) `(list 'eql ,(second spec)) `',spec)))
          ',(signature-with-metadata signature (append args extra))
          (lambda (,next ,@args ,@bindings)
            (declare (ignorable ,next))
            ,@decls
            (,*method-scope* ,(method-context s next name qualifier specs args extra originals)
             ,@(bind-originals originals args
                               `((,(standard-name s "BLOCK") ,(if (consp name) (second name) name)
                                  ,@tail))))))))))

(defun qualifier-count (tail)
  (loop for x in tail while (and x (atom x)) count t))

;;; The qualifiers before a method's lambda list: :PRIMARY for none, the
;;; qualifier itself for one, and a list for several.
(defun pop-method-qualifiers (tail)
  (let ((qualifiers (subseq tail 0 (qualifier-count tail))))
    (cond ((null qualifiers) :primary)
          ((cdr qualifiers) qualifiers)
          (t (car qualifiers)))))

;;; All short combinations, including APPEND, validate the applicable
;;; methods together before invoking even the outermost :AROUND.
(defun combination-signature (signature options)
  (let ((option (assoc :method-combination options)))
    (cond ((null option) signature)
          ((and (symbolp (second option)) (string= (symbol-name (second option)) "STANDARD")
                (null (cddr option)))
           signature)
          ((and (second option) (symbolp (second option)))
           (append signature (list (list* :combination (second option) (cddr option)))))
          (t (error "Unsupported generic option ~S" option)))))

;;; Preserve the diagnostic when the target condition library is available.
(defun definition-error (s control &rest arguments)
  (let ((report (and (world-condition-package (session-world s))
                     (gethash (condition-symbol s "%PROGRAM-ERROR") (session-helpers s)))))
    (if report
        (funcall report (apply #'format nil control arguments))
        (error 'program-error))))

(defun check-generic-binding (s name)
  ;; Check before publishing a callable, including when loading a FASL.
  (when (and (session-function-publisher s) (world-resident (session-world s))
             (or (and (symbolp name) (or (special-operator-p name) (read-macro-function name)))
                 (and (fboundp name)
                      (not (typep (fdefinition name) 'generic-function)))))
    (definition-error s "~S already names a non-generic operator" name)))

(defun check-generic-options (s name args options)
  (let ((seen nil) (order args))
    (dolist (option options)
      (unless (consp option) (definition-error s "Invalid generic option ~S" option))
      (let ((key (car option)))
        (unless (member key '(:method declare))
          (when (member key seen) (definition-error s "Duplicate generic option ~S" key))
          (push key seen))
        (case key
          (:argument-precedence-order (setf order (cdr option)))
          (:documentation
           (unless (and (= (length option) 2) (stringp (second option)))
             (definition-error s "Invalid generic documentation ~S" option)))
          (:method-class
           (unless (and (= (length option) 2) (symbolp (second option)) (second option))
             (definition-error s "Invalid method class ~S" option)))
          ((:method :method-combination :generic-function-class declare))
          (otherwise (definition-error s "Unsupported generic option ~S" option)))))
    (unless (and (every #'symbolp args) (= (length args) (length (remove-duplicates args)))
                 (= (length order) (length args)) (null (set-exclusive-or args order)))
      (definition-error s "Invalid argument precedence order for ~S" name))
    order))

(defun register-generic (s form early)
  (destructuring-bind (op name parameters &rest options) form
    (declare (ignore op))
    (when early (check-generic-binding s name))
    (let* ((args (required-parameters parameters))
           (order (check-generic-options s name args options))
           (signature (combination-signature (generic-signature (nthcdr (length args) parameters))
                                             options))
           (signature (signature-with-metadata
                       signature (loop for option in options when (eq (car option) 'declare)
                                         append (cdr option))))
           (signature (signature-with-method-class signature (second (assoc :method-class options))))
           (plan (ensure-generic-plan s name args signature :defgeneric early)))
      (setf (cdr (cdr (generic-plan-state plan)))
            (mapcar (lambda (arg) (position arg args)) order))
      (note-generic-lambda-list s plan parameters)
      (when (and (not early) (session-native-file-p s))
        (record-action s (list :generic (list name signature (generic-plan-order plan) parameters))))
      (dolist (option options)
        (when (eq (car option) :method)
          (register-method s name (cdr option) early nil t))))))

(defun ensure-live-generic (name parameters supplied order order-p old method-class)
  ;; Unlike DEFGENERIC, an explicit ENSURE retains all existing methods,
  ;; declarations and the method combination. Validate before publishing.
  (let* ((s (resident-session))
         (args (required-parameters parameters))
         (prior (second old))
         (signature (cond (supplied
                           (append (generic-signature (nthcdr (length args) parameters))
                                   (cdddr prior)))
                          (prior prior)
                          (t '(0 nil nil nil nil :unspecified))))
         (names (check-generic-options s name args
                                       (when order-p (list (cons :argument-precedence-order order)))))
         (positions (if (and old (not order-p) (= (length args) (length (cddr old))))
                        (cddr old)
                        (mapcar (lambda (arg) (position arg args)) names)))
         (plan (ensure-generic-plan s name args (signature-with-method-class signature method-class) t t))
         (state (generic-plan-state plan)))
    (setf (cddr state) positions
          (car state) (copy-list (car state)))
    (when supplied (note-generic-lambda-list s plan parameters))
    (fdefinition name)))

(defun class-generic-plans (s &optional emit)
  ;; The cold registrar and the MOP entry must share the same state.
  ;; Adding, removing or replacing a method publishes a new method list.
  (flet ((register (name state-name signature methods)
           (let* ((plan (ensure-generic-plan s (standard-name s name) '(class) signature t nil))
                  (state (generic-plan-state plan)))
             (loop for (specializer method) in methods
                   for specs = (list (standard-name s specializer))
                   unless (some (lambda (row) (and (eq (first row) :primary)
                                                  (equal (third row) specs))) (car state))
                     do (install-method-row s plan :primary (mop-symbol s method) specs
                                            (if (eq (second signature) :allow)
                                                '(0 :rest nil) signature) nil))
             (when emit
               (let ((standard (and (= (length (car state)) (length methods))
                                    (every (lambda (row)
                                             (member (second row) methods
                                                     :key (lambda (m) (mop-symbol s (second m)))))
                                           (car state))
                                    (car state))))
                 (install-definition s
                   `(,(standard-name s "DEFUN") ,(mop-symbol s state-name) ()
                     (,(standard-name s "VALUES") ',state ',standard)) nil t))))))
    (register "CLASS-NAME" "%CLASS-NAME-STATE" '(0 nil nil)
              '(("CLASS" "%STANDARD-CLASS-NAME")))
    (register "MAKE-INSTANCE" "%CREATION-STATE" '(0 :allow nil)
              '(("SYMBOL" "%MAKE-INSTANCE-BY-NAME") ("CLASS" "%MAKE-INSTANCE-BY-CLASS")))))

(defun initialization-plan (s &optional reinitialize)
  ;; The standard primary accepts the complete argument list. Its &REST
  ;; parameter does not make arbitrary keywords valid for MAKE-INSTANCE.
  (let* ((name (standard-name s (if reinitialize "REINITIALIZE-INSTANCE" "INITIALIZE-INSTANCE")))
         (plan (ensure-generic-plan s name '(object) '(0 :allow nil) t nil)))
    (unless (some (lambda (row) (and (eq (first row) :primary) (equal (third row) '(t))))
                  (generic-plan-methods plan))
      (install-method-row s plan :primary
                          (mop-symbol s (if reinitialize "%STANDARD-REINITIALIZE" "%STANDARD-INITIALIZE"))
                          '(t) '(0 :rest nil) nil))
    plan))

(defun slot-unbound-plan (s)
  (let ((plan (ensure-generic-plan s (standard-name s "SLOT-UNBOUND")
                                   '(class instance name) '(0 nil nil) t nil)))
    (unless (some (lambda (row) (and (eq (first row) :primary) (equal (third row) '(t t t))))
                  (generic-plan-methods plan))
      (install-method-row s plan :primary (condition-symbol s "%STANDARD-SLOT-UNBOUND")
                          '(t t t) '(0 nil nil) nil))
    plan))

;;; CLHS 7.6.6: dispatch calls NO-APPLICABLE-METHOD when no method
;;; applies. The standard method signals an error.
(defun no-applicable-method-plan (s)
  (let ((plan (ensure-generic-plan s (standard-name s "NO-APPLICABLE-METHOD")
                                   '(generic-function) '(0 :rest nil) t nil)))
    (unless (some (lambda (row) (and (eq (first row) :primary) (equal (third row) '(t))))
                  (generic-plan-methods plan))
      (install-method-row s plan :primary (mop-symbol s "%STANDARD-NO-APPLICABLE-METHOD")
                          '(t) '(0 :rest nil) nil))
    plan))

;;; Standard generic functions whose standard method is a MOP library
;;; function taking the next method first: (NAME REQUIRED SIGNATURE
;;; METHOD SPECIALIZERS).
;;; A generic that allows other keys has a standard method taking &REST.
(defparameter *standard-generic-rows*
  '(("UPDATE-INSTANCE-FOR-REDEFINED-CLASS" (instance added discarded plist) (0 :allow nil)
     "%STANDARD-UPDATE-INSTANCE-METHOD" (t t t t))
    ;; Any initarg reaches it; its standard method takes &REST, so only
    ;; other methods' keywords become valid initargs (CLHS 7.1.2).
    ("CHANGE-CLASS" (instance new-class) (0 :allow nil) "%CHANGE-CLASS-BY-NAME" (t symbol))
    ("CHANGE-CLASS" (instance new-class) (0 :allow nil) "%CHANGE-CLASS-BY-CLASS" (standard-object standard-class))
    ("SHARED-INITIALIZE" (instance slot-names) (0 :allow nil) "%STANDARD-SHARED-INITIALIZE" (t t))
    ("UPDATE-INSTANCE-FOR-DIFFERENT-CLASS" (previous current) (0 :allow nil)
     "%STANDARD-UPDATE-FOR-DIFFERENT-CLASS" (t t))
    ("SLOT-MISSING" (class object slot-name operation) (1 nil nil) "%STANDARD-SLOT-MISSING" (t t t t))
    ("NO-NEXT-METHOD" (generic-function method) (0 :rest nil) "%STANDARD-NO-NEXT-METHOD" (t t))
    ("ADD-METHOD" (generic-function method) (0 nil nil) "%STANDARD-ADD-METHOD" (t t))
    ("REMOVE-METHOD" (generic-function method) (0 nil nil) "%STANDARD-REMOVE-METHOD" (t t))
    ("FIND-METHOD" (generic-function qualifiers specializers) (1 nil nil) "%STANDARD-FIND-METHOD" (t t t))
    ("METHOD-QUALIFIERS" (method) (0 nil nil) "%STANDARD-METHOD-QUALIFIERS" (t))
    ("ALLOCATE-INSTANCE" (class) (0 :allow nil) "%STANDARD-ALLOCATE-INSTANCE" (t))
    ("DOCUMENTATION" (object doc-type) (0 nil nil) "%STANDARD-DOCUMENTATION" (t t))
    ("FUNCTION-KEYWORDS" (method) (0 nil nil) "%STANDARD-FUNCTION-KEYWORDS" (t))
    ("MAKE-LOAD-FORM" (object) (1 nil nil) "%STANDARD-MAKE-LOAD-FORM" (t))
    ("MAKE-INSTANCES-OBSOLETE" (class) (0 nil nil) "%STANDARD-MAKE-INSTANCES-OBSOLETE" (t))
    ("COMPUTE-APPLICABLE-METHODS" (generic-function arguments) (0 nil nil)
     "%STANDARD-COMPUTE-APPLICABLE-METHODS" (t t))
    ("DESCRIBE-OBJECT" (object stream) (0 nil nil) "%STANDARD-DESCRIBE-OBJECT" (t t))
    ("PRINT-OBJECT" (object stream) (0 nil nil) "%STANDARD-PRINT-OBJECT" (t t))))

(defun standard-generic-plans (s)
  (let ((plans nil))
    (loop for (name required signature method types) in *standard-generic-rows*
          for plan = (ensure-generic-plan s (standard-name s name) required signature t nil)
          for specs = (mapcar (lambda (type) (standard-name s (symbol-name type))) types)
          ;; Documentation lives with the package registry.
          for body = (if (equal name "DOCUMENTATION")
                         (intern method (world-package-library (session-world s)))
                         (mop-symbol s method))
          do (unless (some (lambda (row) (and (eq (first row) :primary) (equal (third row) specs)))
                           (generic-plan-methods plan))
               (install-method-row s plan :primary body specs
                                   (if (eq (second signature) :allow)
                                       (list (first signature) :rest nil)
                                       signature)
                                   nil))
             ;; Multiple standard methods share one entry and dispatch state.
             (pushnew plan plans))
    (nreverse plans)))

(defun emit-generic-entry (s plan)
  (let* ((args (loop repeat (generic-plan-arity plan) collect (gensym)))
         (signature (generic-plan-signature plan))
         (name (generic-plan-name plan))
         (rest (when (or (plusp (first signature)) (second signature)) (gensym))))
    (install-definition s
      `(,(standard-name s "DEFUN")
        ,(or (library-binding s name) name)
        (,@args ,@(when rest (list '&rest rest)))
         (,(mop-symbol s "%DISPATCH") ',name ',(generic-plan-state plan)
           ,(cond ((null args) rest)
                  (rest `(list* ,@args ,rest))
                  (t `(list ,@args))) nil)) nil t
      (and (consp name) (member (second name) (list (standard-name s "CLASS-NAME")
                                                     (standard-name s "DOCUMENTATION")))))))

(defun emit-initialization-state (s)
  ;; Layouts are numbered in declaration order, including source structures
  ;; that preceded the MOP. The live compiler needs this image's exact ID.
  ;; EMIT-WRITER-ENTRY checks the obsolescence token directly.
  (let ((slots (getf (gethash (mop-symbol s "%META") (session-layouts s)) :slots)))
    (unless (and (eq (getf (nth 13 slots) :name) (mop-symbol s "LAYOUT"))
                 (every (lambda (slot) (eq (getf slot :type) t)) slots))
      (error "Incompatible private class layout")))
  (let* ((name (mop-symbol s "%INSTANCE"))
         (index (position name (session-layout-order s)))
         (slots (getf (gethash name (session-layouts s)) :slots)))
    (unless (and index (equal (mapcar (lambda (slot) (symbol-name (getf slot :name))) slots)
                              '("CLASS" "FIELDS"))
                 (every (lambda (slot) (eq (getf slot :type) t)) slots))
      (error "Incompatible private instance layout"))
    (install-definition s
      `(,(standard-name s "DEFUN") ,(mop-symbol s "%INSTANCE-LAYOUT") ()
        ,(+ egcl.abi::+first-instance-layout+ index)) nil t))
  (install-definition s
    `(,(standard-name s "DEFUN") ,(mop-symbol s "%CONDITION-HIERARCHY") ()
      ',(loop for (name . plan) in (reverse (world-condition-plans (session-world s)))
              collect (list name (condition-plan-parents plan) (condition-plan-precedence plan))))
    nil t)
  (class-generic-plans s t)
  (emit-generic-entry s (slot-unbound-plan s))
  (emit-generic-entry s (no-applicable-method-plan s))
  (dolist (plan (standard-generic-plans s))
    (emit-generic-entry s plan)
    ;; MAKE-INSTANCE's plans check SHARED-INITIALIZE's methods.
    (when (eq (generic-plan-name plan) (standard-name s "SHARED-INITIALIZE"))
      (install-definition s
        `(,(standard-name s "DEFUN") ,(mop-symbol s "%SHARED-INITIALIZATION-STATE") ()
          ',(generic-plan-state plan)) nil t)))
  (install-definition s
    `(,(standard-name s "DEFUN") ,(mop-symbol s "%REINITIALIZATION-STATE") ()
      ',(generic-plan-state (initialization-plan s t))) nil t)
  (install-definition s
    `(,(standard-name s "DEFUN") ,(mop-symbol s "%INITIALIZATION-STATE") ()
      ',(generic-plan-state (initialization-plan s))) nil t))

(defun emit-generic-entries (s)
  ;; Register before the cold image enumerates generic functions. The
  ;; MOP unit emits the entry even for the incremental compiler.
  (class-generic-plans s)
  (slot-unbound-plan s)
  (no-applicable-method-plan s)
  (standard-generic-plans s)
  (initialization-plan s t)
  ;; The MOP library supplies the initialization entry and shares its
  ;; method set with MAKE-INSTANCE for applicable keyword validation.
  (dolist (plan (reverse (world-generics (session-world s))))
    (unless (member (generic-plan-name plan)
                    (list* (standard-name s "CLASS-NAME") (standard-name s "MAKE-INSTANCE")
                          (standard-name s "INITIALIZE-INSTANCE") (standard-name s "REINITIALIZE-INSTANCE")
                          (standard-name s "SLOT-UNBOUND") (standard-name s "NO-APPLICABLE-METHOD")
                          (mapcar (lambda (row) (standard-name s (car row))) *standard-generic-rows*)))
      (emit-generic-entry s plan))))

(defun image-class-plan (s name)
  ;; A class defined in the running image but unknown to this session,
  ;; such as one from the saved REPL unit, as (NAME . DIRECT-SUPERS).
  (let ((fn (gethash (mop-symbol s "%CLASS-DIRECT-NAMES") (session-helpers s))))
    (when fn
      (let ((bases (funcall fn name)))
        (when bases (cons name bases))))))

#+egcl
(defun resolve-class-order (name bases direct)
  (class-precedence name bases
                    (lambda (base) (unless (eq base t) (funcall direct base)))))

(defun funcallable-metaclass-name-p (s name)
  ;; FUNCALLABLE-STANDARD-CLASS, or in a running image a subclass of it.
  (let ((standard (target-symbol (session-world s) "EGCL-EXT" "FUNCALLABLE-STANDARD-CLASS")))
    (or (eq name standard)
        #+egcl (and name (symbolp name) (world-resident (session-world s))
                    (find-class name nil) (subtypep name standard) t))))

(defun class-definition-forms (s form nested)
  (destructuring-bind (op name parents slots &rest options) form
    (declare (ignore op))
    (let* ((w (session-world s))
           (root (standard-name s "STANDARD-OBJECT"))
           ;; AMOP: a funcallable class with no superclasses gets this one.
           (funcallable-root (target-symbol w "EGCL-EXT" "FUNCALLABLE-STANDARD-OBJECT"))
           (bases (or parents
                      (list (if (funcallable-metaclass-name-p
                                 s (second (find :metaclass options
                                                 :key (lambda (o) (and (consp o) (car o))))))
                                funcallable-root
                                root))))
           (prior (assoc name (world-class-plans w)))
           (seen nil) (rows nil) (methods nil) (defaults nil) (default-keys nil) (metaclass nil)
           (standard-metaclasses (list (standard-name s "STANDARD-CLASS")
                                       (target-symbol w "EGCL-EXT" "FUNCALLABLE-STANDARD-CLASS")))
           ;; Options a user metaclass gives meaning to (AMOP 5.4.2).
           (class-options nil) (class-keys nil) (user-metaclass nil))
      (unless (and name (symbolp name)
                   ;; A running image redefines a class (CLHS 4.3.6).
                   (or (not prior) (world-resident w))
                   (= (length bases) (length (remove-duplicates bases))))
        (definition-error s "Invalid or duplicate class ~S" name))
      (dolist (option options)
        (unless (and (consp option) (not (member (car option) class-keys)))
          (definition-error s "Invalid or duplicate class option ~S" option))
        (push (car option) class-keys)
        (case (car option)
          (:documentation
           (unless (and (= (length option) 2) (stringp (second option)))
             (definition-error s "Invalid class documentation ~S" option)))
          (:metaclass
           ;; A running image can use a user metaclass; it checks the class.
           (unless (and (= (length option) 2) (not metaclass) (symbolp (second option))
                        (or (member (second option) standard-metaclasses) (world-resident w)))
             (definition-error s "Unsupported class option ~S" option))
           (setf metaclass (second option)
                 user-metaclass (not (member (second option) standard-metaclasses))))
          (:default-initargs
           (loop for tail on (cdr option) by #'cddr
                 for key = (first tail) do
             (unless (and (cdr tail) (symbolp key) (not (member key default-keys)))
               (error 'program-error))
             (push key default-keys)
             (push `(cons ',key (function (lambda () ,(second tail)))) defaults)))
          (otherwise
           (unless (keywordp (car option))
             (definition-error s "Unsupported class option ~S" option))
           (push option class-options))))
      (when (and class-options (not user-metaclass))
        (definition-error s "Unsupported class option ~S" (first class-options)))
      (dolist (slot slots)
        (let* ((field (if (consp slot) (car slot) slot))
               (attrs (and (consp slot) (cdr slot)))
               (keys nil) (init nil) (allocation nil) (singletons nil)
               (initform nil) (type t) (readers nil) (writers nil) (documentation nil)
               (extra nil))
          (unless (and (symbolp field) (not (member field seen)) (evenp (length attrs)))
            (definition-error s "Invalid slot ~S" slot))
          (push field seen)
          (loop for (key value) on attrs by #'cddr do
            (when (member key '(:initform :allocation :documentation :type))
              (when (member key singletons)
                (definition-error s "Duplicate ~S for slot ~S" key field))
              (push key singletons))
            (case key
              (:initarg (push value keys))
              (:initform
               (setf init `(function (lambda () ,value)) initform value))
              ((:accessor :reader :writer)
               (unless (eq key :writer) (push value readers))
               (unless (eq key :reader)
                 (push (if (eq key :writer) value (list (standard-name s "SETF") value)) writers))
               (let ((object (make-symbol "OBJECT")) (arg (make-symbol "VALUE"))
                     (read (standard-name s "SLOT-VALUE")) (store (standard-name s "SETF")))
                 (unless (eq key :writer)
                   (push (list value `(((,object ,name)) (,read ,object ',field)) field) methods))
                 (unless (eq key :reader)
                   ;; Carry the physical slot name through the same FASL
                   ;; action as a reader. Arity distinguishes the access.
                   (push (list (if (eq key :writer) value (list store value))
                               `((,arg (,object ,name)) (,store (,read ,object ',field) ,arg))
                               field) methods))))
              (:allocation
               (unless (member value '(:class :instance))
                 (definition-error s "Unsupported slot allocation ~S" value))
               (setf allocation value))
              (:documentation
               (unless (stringp value) (definition-error s "Invalid documentation for slot ~S" field))
               (setf documentation value))
              (:type (setf type value))
              (otherwise
               ;; A user metaclass's slot definitions take other options.
               (unless (and user-metaclass (keywordp key))
                 (definition-error s "Unsupported slot option ~S" key))
               (setf extra (append extra (list key value))))))
          ;; The fifth element is what the MOP's slot definitions report.
          (push `(list ',field ',(nreverse keys) ,init ,(eq allocation :class)
                       '(:initform ,initform :type ,type :allocation ,(or allocation :instance)
                         :readers ,(nreverse readers) :writers ,(nreverse writers)
                         :documentation ,documentation :extra ,extra))
                rows)))
      (let* ((forward nil)
             (order (unless nested
                      (class-precedence name bases
                        (lambda (base)
                          (cond ((eq base root) (list t))
                                ((eq base funcallable-root) (list (standard-name s "FUNCTION") root))
                                ((eq base (standard-name s "FUNCTION")) (list t))
                                ;; Gray stream classes are streams.
                                ((eq base (standard-name s "STREAM")) (list t))
                                ((eq base t) nil)
                                (t (cdr (or (assoc base (world-class-plans w))
                                            (image-class-plan s base)
                                            (when (world-resident w)
                                              (setf forward t)
                                              (list base))
                                            (definition-error s "Unknown superclass ~S" base)))))))))
             (resolver (when (world-resident w)
                         (intern "RESOLVE-CLASS-ORDER" (lookup-package w "EGCL.XC"))))
             (install `(,(mop-symbol s "%DEFINE-CLASS") ',name ',bases ',(unless forward order)
                        (list ,@(nreverse rows))
                        ,@(when (or defaults metaclass resolver class-options)
                            (list `(list ,@(nreverse defaults))))
                        ,@(when (or metaclass resolver class-options)
                            (list `',(or metaclass (standard-name s "STANDARD-CLASS"))))
                        ,@(when (or resolver class-options)
                            (list (and resolver (list 'function resolver))))
                        ;; Class options as initargs: (:NOTE A B) gives :NOTE (A B).
                        ,@(when class-options
                            (list `',(loop for (key . values) in (reverse class-options)
                                           append (list key values)))))))
        (values install (nreverse methods) bases)))))

(defun environment-class (env name make)
  ;; A compile-only DEFCLASS is visible to later expanders. Materialize
  ;; its identity on demand, without evaluating slot initializers.
  (let* ((s (environment-session env))
         (entry (assoc name (session-compile-classes s))))
    (when entry
      (or (fourth entry)
          (setf (fourth entry) (funcall make name (second entry) (third entry)))))))

(defun register-class (s form now loadp env)
  (multiple-value-bind (install methods bases) (class-definition-forms s form nil)
    (let* ((w (session-world s)) (name (second form))
           (prior (assoc name (world-class-plans w))))
      (when (and (session-native-file-p s) loadp (not now))
        (push (list name bases (second (assoc :metaclass (cddddr form))) nil)
              (session-compile-classes s)))
      (if prior
          (setf (cdr prior) bases)
          (push (cons name bases) (world-class-plans w))))
    (process-top-level s install now loadp env)
    (dolist (method methods)
      (when (and now (session-helper-installer s))
        (register-method s (first method) (second method) t (third method)))
      (when loadp (register-method s (first method) (second method) nil (third method))))))

(defun nested-class-form (s form)
  ;; Compile the initializer closures in the surrounding lexical environment.
  ;; Resolve the parents and install accessors only when the definition runs.
  (check-new-type-name s (second form))
  (multiple-value-bind (install methods) (class-definition-forms s form t)
    (if methods
        `(,(standard-name s "PROG1") ,install
          ,@(loop for (name tail) in methods
                  collect (nested-method-form s (list* (standard-name s "DEFMETHOD") name tail))))
        install)))

;;; DEFINE-METHOD-COMBINATION. Both forms register a function that takes
;;; the generic function, its applicable methods most specific first and
;;; the :METHOD-COMBINATION options, and returns the effective method.
(defun expand-define-method-combination (s form)
  (destructuring-bind (op name &rest tail) form
    (declare (ignore op))
    (let ((define (mop-symbol s "%DEFINE-METHOD-COMBINATION")))
      (if (or (null tail) (keywordp (first tail)))
          ;; Short form: :AROUND methods and primary methods qualified NAME.
          (let ((operator (getf tail :operator name))
                (identity (getf tail :identity-with-one-argument)))
            (loop for key in tail by #'cddr
                  unless (member key '(:operator :identity-with-one-argument :documentation))
                    do (error "Invalid DEFINE-METHOD-COMBINATION option ~S" key))
            `(progn (,define ',name (,(mop-symbol s "%SHORT-COMBINATION") ',name ',operator ,identity))
                    ',name))
          (expand-long-method-combination s name tail define)))))

(defun expand-long-method-combination (s name tail define)
  (destructuring-bind (lambda-list groups &rest body) tail
    (let ((gf (gensym "GENERIC")) (methods (gensym "METHODS")) (options (gensym "OPTIONS"))
          (lists (gensym "GROUPS")) (arguments nil) (gf-var nil)
          (argument (mop-symbol s "%EFFECTIVE-ARGUMENTS")))
      (loop while (and (consp (car body)) (member (caar body) '(:arguments :generic-function)))
            do (let ((option (pop body)))
                 (if (eq (car option) :arguments)
                     (setf arguments (cdr option))
                     (setf gf-var (second option)))))
      (when (and (stringp (car body)) (cdr body)) (pop body))
      (let ((argument-bindings
              ;; Required, optional and keyword arguments line up by
              ;; section with the generic function's own lambda list.
              (let ((i 0) (mode :required) (out nil))
                (dolist (item arguments (nreverse out))
                  (cond ((member item '(&whole &optional &rest &key &aux &allow-other-keys))
                         (setf mode item i 0))
                        (t (let* ((head (if (consp item) (car item) item))
                                  (var (if (consp head) (second head) head))
                                  (key (when (eq mode '&key)
                                         (if (consp head) (first head) (intern (symbol-name var) :keyword))))
                                  (init (and (consp item) (second item)))
                                  (supplied (and (consp item) (third item))))
                             (push `(,var (,argument ,gf ',mode ,i ',key ',init)) out)
                             (when supplied
                               (push `(,supplied (,argument ,gf ',mode ,i ',key nil t)) out))
                             (incf i)
                             (when (eq mode '&whole) (setf mode :required i 0))))))))
            (group-forms
              (loop for spec in groups
                    collect (destructuring-bind (group-name &rest items) spec
                              (let ((patterns nil) (predicate nil))
                                ;; () is the pattern for unqualified methods.
                                (if (and (car items) (symbolp (car items)) (not (eq (car items) '*))
                                         (not (keywordp (car items))))
                                    (setf predicate (pop items))
                                    (loop while (and items (or (listp (car items)) (eq (car items) '*)))
                                          do (push (pop items) patterns)))
                                `(list ',(nreverse patterns)
                                       ,(when predicate `(function ,predicate))
                                       ,(getf items :order :most-specific-first)
                                       ,(getf items :required)
                                       ',group-name))))))
        `(progn
           (,define ',name
            (lambda (,gf ,methods ,options)
              (declare (ignorable ,gf))
              (destructuring-bind ,lambda-list ,options
                (let* (,@argument-bindings
                       ,@(when gf-var `((,gf-var ,gf)))
                       (,lists (,(mop-symbol s "%GROUP-METHODS") ,methods (list ,@group-forms)))
                       ,@(loop for spec in groups for i from 0
                               collect `(,(car spec) (nth ,i ,lists))))
                  (declare (ignorable ,lists))
                  ,@body))))
           ',name)))))
