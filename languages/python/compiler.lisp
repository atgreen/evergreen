;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Lower resolved Python syntax directly to Evergreen Core. Each Python
;;; function becomes one native Core function. Small integer + and - and
;;; integer comparisons are inline Core operations behind a fixnum guard,
;;; so T2 can speculate on them and fall back to T1 when a guess fails.
;;; Everything else calls a runtime helper with :INVOKE.

(defvar *scope*)          ; the Python scope being compiled
(defvar *globals*)        ; module globals: name -> (value . name)
(defvar *builtins* (make-hash-table :test 'equal))
(defvar *module-name* "__main__")
(defvar *frame* nil)      ; per Core function state, see FRAME below
(defvar *qualname* nil)
(defvar *parameters* nil)  ; names that are always bound on entry

;; KIND is :FUNCTION, :REGION (a try or with body compiled as a closure),
;; :CLASS or :MODULE. LOOP is the innermost loop in this Core function.
;; OUTER-LOOP is true when a loop surrounds this region in the same
;; Python function, so break and continue must leave the closure.
;; In a state machine, HANDLER is the state of the innermost inline
;; exception handler at this point of the code and EXITS the enclosing
;; inline finally and with cleanups, innermost first.
(defstruct frame kind loop outer-loop constants saved-location generator handler exits)
(defstruct (loop-labels (:constructor %loop-labels)) break continue handler exits)

(defun loop-labels (break continue)
  (%loop-labels :break break :continue continue
                :handler (frame-handler *frame*) :exits (frame-exits *frame*)))

(defvar +normal+ (make-symbol "NORMAL"))
(defvar +break+ (make-symbol "BREAK"))
(defvar +continue+ (make-symbol "CONTINUE"))
(defvar +unhandled+ (make-symbol "UNHANDLED"))
(defvar +builtin-range+ nil)
(defstruct (return-signal (:constructor return-signal (value))) value)

(defun global-cell (name &optional (table *globals*))
  (or (gethash name table) (setf (gethash name table) (cons +unbound+ name))))

(defun location-text (loc) (format nil "~A:~D:~D" *source-name* (car loc) (cdr loc)))

(defun fail-at (node message &rest args)
  (let ((loc (second node)))
    (apply #'syntax-fail (car loc) (cdr loc) message args)))

;;; Homes for values used throughout one Core function. They are created
;;; in its prologue so they dominate every use.

(defparameter +prologue-constants+
  (list (cons :unbound +unbound+) (cons :true :true) (cons :false :false)
        (cons :t t) (cons :zero 0) (cons :normal +normal+) (cons :location *location*)))

(defun prologue ()
  (setf (frame-constants *frame*)
        (loop for (key . value) in +prologue-constants+ collect (cons key (literal value)))))

(defun constant (key) (cdr (assoc key (frame-constants *frame*))))

(defmacro with-function-frame ((kind &key outer-loop) &body body)
  `(let ((*frame* (make-frame :kind ,kind :outer-loop ,outer-loop)))
     (prologue)
     ,@body))

(defun invoke (fn &rest homes)
  (apply #'result :invoke (literal fn) homes))

(defun copy-home (h) (result :copy h))

(defun label () (gensym "L"))

;;; Variables

(defpackage :evergreen.python.locals (:use))

;; Core's builder compares names with EQL, so Python names become symbols.
(defun local-key (name) (intern name :evergreen.python.locals))

(defun bind-local (name home) (push (cons (local-key name) home) (builder-locals *body*)))

(defun variable-home (name node)
  (or (lexical-home (local-key name))
      (fail-at node "internal error: no home for ~A" name)))

(defun check-bound (value name kind)
  ;; Branch to a raising helper when VALUE is the unbound marker.
  (let ((slow (label)) (ok (label)))
    (emit :branch-eq value (constant :unbound) slow)
    (emit :jump ok)
    (emit :label slow)
    (invoke #'unbound-error (literal name) (literal kind))
    (emit :label ok)
    value))

(defun unbound-error (name kind)
  (ecase kind
    (:local (py-error "UnboundLocalError" "cannot access local variable '~A' where it is not associated with a value" name))
    (:free (py-error "NameError" "cannot access free variable '~A' where it is not associated with a value in enclosing scope" name))
    (:global (py-error "NameError" "name '~A' is not defined" name))))

(defun load-global (name)
  (let* ((cell (global-cell name)) (builtin (gethash name *builtins*))
         (dst (result :car (literal cell))) (ok (label)) (miss (label)))
    (emit :branch-eq dst (constant :unbound) miss)
    (emit :jump ok)
    (emit :label miss)
    (if builtin
        (let ((slow (label)))
          (emit :copy dst (result :car (literal builtin)))
          (emit :branch-eq dst (constant :unbound) slow)
          (emit :jump ok)
          (emit :label slow))
        nil)
    (invoke #'unbound-error (literal name) (literal :global))
    (emit :label ok)
    dst))

(defun load-name (name node)
  (ecase (name-kind *scope* name)
    (:local (let ((home (variable-home name node)))
              (if (and (member name *parameters* :test #'string=)
                       (not (gethash name (scope-deleted *scope*))))
                  home
                  (check-bound home name :local))))
    (:cell (check-bound (result :car (variable-home name node)) name :local))
    (:free (check-bound (result :car (variable-home name node)) name :free))
    (:global (load-global name))
    (:class-local
     (invoke #'class-load (variable-home ".ns" node) (literal name) (literal (global-cell name))
             (literal (gethash name *builtins*))))))

;; A class body's namespace is a table, or the mapping a metaclass's
;; __prepare__ returned, which sees every name the body binds.

(defun class-load (namespace name cell builtin)
  (multiple-value-bind (value found)
      (if (hash-table-p namespace)
          (gethash name namespace)
          (python-handler-case (values (get-item namespace name) t)
            (py-raised (c)
              (if (instancep (delivered (raised-exception c)) (builtin-type "KeyError"))
                  (values nil nil)
                  (resignal c)))))
    (cond (found value)
          ((not (eq (car cell) +unbound+)) (car cell))
          ((and builtin (not (eq (car builtin) +unbound+))) (car builtin))
          (t (unbound-error name :global)))))

(defun class-store (namespace name value)
  (if (hash-table-p namespace)
      (progn (note-order namespace name)
             (setf (gethash name namespace) value))
      (set-item namespace name value))
  nil)

(defun current-module-name (globals default)
  (let ((cell (gethash "__name__" globals)))
    (if (and cell (stringp (car cell))) (car cell) default)))

(defun locals-dict (&rest names-and-values)
  "What locals() returns in a function: the names that have a value."
  (let ((d (make-dict)))
    (loop for (name value) on names-and-values by #'cddr
          do (unless (eq value +unbound+) (dict-set d name value)))
    d))

(defun class-locals (namespace)
  (if (hash-table-p namespace) (namespace-proxy namespace nil) namespace))

(defun store-name (name value node)
  (ecase (name-kind *scope* name)
    (:local (emit :copy (variable-home name node) value))
    ((:cell :free) (emit :cell-store (variable-home name node) value))
    (:global (emit :cell-store (literal (global-cell name)) value))
    (:class-local (invoke #'class-store (variable-home ".ns" node) (literal name) value))))

(defun delete-name (name node)
  (ecase (name-kind *scope* name)
    (:local (check-bound (variable-home name node) name :local)
     (emit :copy (variable-home name node) (constant :unbound)))
    ((:cell :free) (check-bound (result :car (variable-home name node)) name :local)
     (emit :cell-store (variable-home name node) (constant :unbound)))
    (:global (invoke #'delete-global (literal (global-cell name))))
    (:class-local (invoke #'class-delete (variable-home ".ns" node) (literal name)))))

(defun delete-global (cell)
  (when (eq (car cell) +unbound+) (unbound-error (cdr cell) :global))
  (setf (car cell) +unbound+)
  nil)

(defun class-delete (namespace name)
  (if (hash-table-p namespace)
      (unless (remhash name namespace) (unbound-error name :global))
      (delete-item namespace name))
  nil)

;;; Expressions

(defun walrus-inside-p (node)
  ;; Walk conses, including dotted (line . column) pairs and dict entries.
  (and (consp node)
       (or (eq (car node) :walrus)
           (walrus-inside-p (car node))
           (walrus-inside-p (cdr node)))))

(defun operands (nodes)
  ;; Evaluate left to right. Snapshot a variable's home when a later
  ;; operand could rebind it with an assignment expression.
  (loop for (node . more) on nodes
        for h = (expression node)
        collect (if (and more (some #'walrus-inside-p more)) (copy-home h) h)))

(defun fixnum-guard (homes slow)
  (dolist (h homes)
    (emit :branch-nil (result :fixnum-test h (constant :t) most-negative-fixnum most-positive-fixnum) slow)))

(defun integer-guard (homes slow)
  ;; Fixnum or bignum. Lisp integer arithmetic is exactly Python's, so
  ;; both reach the inline operation. T2 speculates on the profiled
  ;; fixnum case and a bignum then takes a recorded miss back to T1.
  (dolist (h homes)
    (let ((ok (label)) (big (label)))
      (emit :branch-nil (result :fixnum-test h (constant :t) most-negative-fixnum most-positive-fixnum) big)
      (emit :jump ok)
      (emit :label big)
      (emit :branch-nil (result :tag-test h (constant :t) :bignum) slow)
      (emit :label ok))))

(defun arithmetic (op x y fallback)
  ;; X and Y are already evaluated. The inline :ADD or :SUB is what T2
  ;; profiles and specializes. Anything other than two small integers
  ;; takes the general path.
  (let ((dst (home)) (slow (label)) (done (label)))
    (integer-guard (list x y) slow)
    (emit op dst x y)
    (emit :jump done)
    (emit :label slow)
    (emit :copy dst (invoke fallback x y))
    (emit :label done)
    dst))

(defparameter +binary-functions+ (make-hash-table :test 'equal))
(defun binary-function (op)
  (or (gethash op +binary-functions+)
      (setf (gethash op +binary-functions+)
            (cond ((string= op "+") #'add)
                  ((string= op "-") #'subtract)
                  ((string= op "*") #'multiply)
                  ((string= op "%") #'modulo)
                  ((string= op "//") #'floor-divide)
                  ((string= op "/") #'divide)
                  ((string= op "&") #'py-bit-and)
                  ((string= op "|") #'py-bit-or)
                  ((string= op "^") #'py-bit-xor)
                  ((string= op "<<") #'shift-left)
                  ((string= op ">>") #'shift-right)
                  (t (lambda (x y) (binary-operation op x y)))))))

(defparameter +inplace-functions+ (make-hash-table :test 'equal))
(defun inplace-function (op)
  (or (gethash op +inplace-functions+)
      (setf (gethash op +inplace-functions+) (lambda (x y) (inplace-operation op x y)))))

(defun binary (op x y)
  (cond ((string= op "+") (arithmetic :add x y #'add))
        ((string= op "-") (arithmetic :sub x y #'subtract))
        (t (invoke (binary-function op) x y))))

(defun expression (node)
  (destructuring-bind (kind loc &rest fields) node
    (declare (ignorable loc))
    (ecase kind
      (:const (let ((v (first fields))) (if (null v) (result :nil) (literal v))))
      (:name (load-name (first fields) node))
      (:binop (destructuring-bind (x y) (operands (list (second fields) (third fields)))
                (binary (first fields) x y)))
      (:unary
       (let ((op (first fields)))
         (if (string= op "not")
             (truth-value node t)
             (let ((x (expression (second fields))))
               (cond ((string= op "-")
                      (arithmetic :sub (constant :zero) x (lambda (zero x) (declare (ignore zero)) (negate x))))
                     ((string= op "+") (invoke #'positive x))
                     (t (invoke #'invert x)))))))
      (:boolop (boolean-operation node))
      (:compare (truth-value node nil))
      (:call (call-expression node))
      (:attr (invoke #'py-getattr (expression (first fields)) (literal (second fields))))
      (:subscript (destructuring-bind (x key) (operands (list (first fields) (second fields)))
                    (invoke #'get-item x key)))
      (:slice (apply #'invoke #'py-slice
                     (mapcar (lambda (f) (if f (expression f) (result :nil))) fields)))
      (:tuple (sequence-display #'vector #'tuple-from-parts (first fields)))
      (:list (sequence-display #'py-list #'list-from-parts (first fields)))
      (:set (sequence-display #'set-of #'set-from-parts (first fields)))
      (:dict (dict-display (first fields)))
      (:starred (fail-at node "can't use starred expression here"))
      (:ifexp (destructuring-bind (test body orelse) fields
                (let ((dst (home)) (no (label)) (done (label)))
                  (branch-false test no)
                  (emit :copy dst (expression body))
                  (emit :jump done)
                  (emit :label no)
                  (emit :copy dst (expression orelse))
                  (emit :label done)
                  dst)))
      (:lambda (make-function node "<lambda>" (first fields)
                              (list (list :return loc (second fields))) nil))
      ((:listcomp :setcomp :dictcomp) (comprehension node))
      (:genexp (generator-expression node))
      (:fstring (apply #'invoke #'concatenate-strings
                       (mapcar (lambda (part) (if (stringp part) (literal part) (format-field part)))
                               (first fields))))
      (:walrus (let ((value (copy-home (expression (second fields)))))
                 (store-name (first fields) value node)
                 value))
      (:yield (let ((value (if (first fields) (expression (first fields)) (result :nil))))
                (if (frame-generator *frame*) (yield-point value) (invoke #'generator-yield value))))
      (:yield-from (if (frame-generator *frame*)
                       (yield-from-point (expression (first fields)))
                       (invoke #'yield-from (expression (first fields)))))
      ;; await delegates to a coroutine as yield from does to a generator.
      (:await (let ((awaited (invoke #'awaitable-iterator (expression (first fields)))))
                (if (frame-generator *frame*)
                    (yield-from-point awaited)
                    (invoke #'yield-from awaited)))))))

(defun concatenate-strings (&rest parts) (apply #'concatenate 'string parts))

(defun format-field (part)
  (destructuring-bind (expr conversion spec) part
    (let ((value (expression expr)))
      (invoke #'format-value value (literal conversion)
              (if spec
                  (apply #'invoke #'concatenate-strings
                         (mapcar (lambda (p) (if (stringp p) (literal p) (format-field p))) spec))
                  (result :nil))))))

(defun format-value (value conversion spec)
  (let ((value (case conversion
                 (#\r (py-repr value)) (#\s (py-str value)) (#\a (ascii-repr value))
                 (t value))))
    (py-format value (or spec ""))))

(defun boolean-operation (node)
  ;; x or y keeps the identity of whichever operand decided.
  (destructuring-bind (op left right) (cddr node)
    (let ((dst (home)) (done (label)))
      (emit :copy dst (expression left))
      (if (string= op "or") (branch-true-home dst done) (branch-false-home dst done))
      (emit :copy dst (expression right))
      (emit :label done)
      dst)))

(defun branch-false-home (h target)
  ;; Jump to TARGET when H is false by Python's rules. Test None and the
  ;; booleans inline before calling the general truth protocol.
  (let ((yes (label)) (other (label)))
    (emit :branch-nil h target)
    (emit :branch-eq h (constant :false) target)
    (emit :branch-eq h (constant :true) yes)
    (emit :branch-nil (result :fixnum-test h (constant :t) most-negative-fixnum most-positive-fixnum) other)
    (emit :branch-eq h (constant :zero) target)
    (emit :jump yes)
    (emit :label other)
    (emit :branch-eq (invoke #'truth h) (constant :false) target)
    (emit :label yes)))

(defun branch-true-home (h target)
  (let ((no (label)))
    (branch-false-home h no)
    (emit :jump target)
    (emit :label no)))

(defun ordered-op-p (op) (member op '("<" "<=" ">" ">=" "==" "!=") :test #'string=))

(defun fixnum-comparison (op x y false-target)
  ;; X and Y are known small integers.
  (cond ((string= op "<") (emit :branch-real-ge x y false-target))
        ((string= op ">=")
         (let ((ok (label))) (emit :branch-real-ge x y ok) (emit :jump false-target) (emit :label ok)))
        ((string= op ">") (emit :branch-real-ge y x false-target))
        ((string= op "<=")
         (let ((ok (label))) (emit :branch-real-ge y x ok) (emit :jump false-target) (emit :label ok)))
        ((string= op "==")
         (let ((ok (label))) (emit :branch-eq x y ok) (emit :jump false-target) (emit :label ok)))
        (t (emit :branch-eq x y false-target))))

(defun comparison-step (op x y false-target)
  ;; Jump to FALSE-TARGET unless X OP Y. Inline integer comparisons.
  (cond
    ((ordered-op-p op)
     (let ((slow (label)) (done (label)))
       ;; FIXNUM-COMPARISON tests == by identity, valid only for fixnums.
       (fixnum-guard (list x y) slow)
       (fixnum-comparison op x y false-target)
       (emit :jump done)
       (emit :label slow)
       (branch-false-home (invoke (comparison-function op) x y) false-target)
       (emit :label done)))
    ((string= op "is") (let ((ok (label)))
                         (emit :branch-eq x y ok) (emit :jump false-target) (emit :label ok)))
    ((string= op "is not") (emit :branch-eq x y false-target))
    (t (branch-false-home (invoke (comparison-function op) x y) false-target))))

(defun comparison-function (op)
  (cond ((string= op "==") #'equal-op)
        ((string= op "!=") #'not-equal-op)
        ((string= op "in") (lambda (x y) (contains y x)))
        ((string= op "not in") (lambda (x y) (not-contains y x)))
        ((string= op "is") #'identical)
        ((string= op "is not") (lambda (x y) (py-not (identical x y))))
        (t (or (gethash op +binary-functions+)
               (setf (gethash op +binary-functions+) (lambda (x y) (compare op x y)))))))

(defun branch-false (node target)
  "Jump to TARGET when NODE is false. Fall through when it is true."
  (case (car node)
    (:compare
     (destructuring-bind (first rest) (cddr node)
       (let ((left (expression first)))
         (loop for ((op . right-node) . more) on rest
               for right = (expression right-node)
               do (when (and more (walrus-inside-p (cdr (car more))))
                    (setf right (copy-home right)))
                  (comparison-step op left right target)
                  (setf left right)))))
    (:boolop
     (destructuring-bind (op left right) (cddr node)
       (if (string= op "and")
           (progn (branch-false left target) (branch-false right target))
           (let ((yes (label)))
             (branch-true left yes)
             (branch-false right target)
             (emit :label yes)))))
    (:unary (if (string= (third node) "not") (branch-true (fourth node) target)
                (branch-false-home (expression node) target)))
    (:const (unless (truthy (third node)) (emit :jump target)))
    (t (branch-false-home (expression node) target))))

(defun branch-true (node target)
  (let ((no (label)))
    (branch-false node no)
    (emit :jump target)
    (emit :label no)))

(defun truth-value (node negate)
  ;; A comparison in value position. Chained comparisons return the
  ;; deciding result in CPython, which for builtin types is a bool.
  (let ((dst (home)) (no (label)) (done (label)))
    (if (and (eq (car node) :compare) (not negate)
             (ordered-op-p (car (first (fourth node))))
             (null (cdr (fourth node))))
        ;; A single rich comparison may return any object.
        (destructuring-bind (x y) (operands (list (third node) (cdr (first (fourth node)))))
          (let ((op (car (first (fourth node)))) (slow (label)))
            (fixnum-guard (list x y) slow)
            (fixnum-comparison op x y no)
            (emit :copy dst (constant :true))
            (emit :jump done)
            (emit :label no)
            (emit :copy dst (constant :false))
            (emit :jump done)
            (emit :label slow)
            (emit :copy dst (invoke (comparison-function op) x y))
            (emit :label done)
            dst))
        (progn
          (branch-false (if negate (fourth node) node) no)
          (emit :copy dst (constant (if negate :false :true)))
          (emit :jump done)
          (emit :label no)
          (emit :copy dst (constant (if negate :true :false)))
          (emit :label done)
          dst))))

;;; Displays

(defun starred-p (node) (eq (car node) :starred))

;;; A display of many constants, such as a table in a library module, is
;;; built from one literal vector. One call takes at most 256 arguments
;;; and one function 1024 homes.

(defparameter +display-limit+ 64)

(defun constant-value (node)
  "The value of a constant expression and true, or NIL and NIL."
  (case (car node)
    (:const (values (third node) t))
    (:unary (multiple-value-bind (v ok) (constant-value (fourth node))
              (if (and ok (realp v) (string= (third node) "-")) (values (- v) t) (values nil nil))))
    (:tuple (let ((items (mapcar (lambda (x) (multiple-value-list (constant-value x))) (third node))))
              (if (every #'second items)
                  (values (coerce (mapcar #'first items) 'simple-vector) t)
                  (values nil nil))))
    (t (values nil nil))))

(defun constant-vector (nodes)
  "A vector of the values of NODES when they are all constants."
  (let ((values (mapcar (lambda (x) (multiple-value-list (constant-value x))) nodes)))
    (and (every #'second values) (coerce (mapcar #'first values) 'simple-vector))))

(defun list-from-vector (v) (make-list-from v))
(defun set-from-vector (v) (make-set (coerce v 'list)))
(defun dict-from-vector (v)
  (let ((d (make-dict)))
    (loop for i from 0 below (length v) by 2 do (dict-set d (svref v i) (svref v (1+ i))))
    d))

(defun sequence-display (simple general items)
  (let ((constants (and (> (length items) +display-limit+) (constant-vector items))))
    (when constants
      (return-from sequence-display
        (cond ((eq simple #'vector) (literal constants))
              ((eq simple #'py-list) (invoke #'list-from-vector (literal constants)))
              (t (invoke #'set-from-vector (literal constants)))))))
  (if (some #'starred-p items)
      ;; Each part is (flag . value): flag true means "splice".
      (apply #'invoke general
             (loop for item in items
                   collect (if (starred-p item) (literal t) (result :nil))
                   collect (expression (if (starred-p item) (third item) item))))
      (apply #'invoke simple (operands items))))

(defun spliced (parts)
  (loop for (flag value) on parts by #'cddr
        if flag append (iterate-list value) else collect value))

(defun tuple-from-parts (&rest parts) (coerce (spliced parts) 'simple-vector))
(defun list-from-parts (&rest parts) (make-list-from (spliced parts)))
(defun set-of (&rest items) (make-set items))
(defun set-from-parts (&rest parts) (make-set (spliced parts)))

(defun dict-display (entries)
  (let ((constants (and (> (length entries) +display-limit+)
                        (notany (lambda (e) (eq (car e) :double-star)) entries)
                        (constant-vector (loop for (key . value) in entries collect key collect value)))))
    (when constants
      (return-from dict-display (invoke #'dict-from-vector (literal constants)))))
  (apply #'invoke #'dict-from-parts
         (loop for (key . value) in entries
               if (eq key :double-star) collect (literal t) and collect (expression value)
               else collect (expression key) and collect (expression value))))

(defun dict-from-parts (&rest parts)
  (let ((d (make-dict)))
    (loop for (key value) on parts by #'cddr
          do (if (eq key t) (update-mapping d value) (dict-set d key value)))
    d))

(defun update-mapping (d value)
  (unless (or (py-dict-p value) (and (py-object-p value) (special-method value "keys")))
    (type-fail "'~A' object is not a mapping" (type-name value)))
  (update-dict d value))

;;; Calls

(defmacro define-fixed-calls (max)
  `(progn
     ,@(loop for n from 0 to max
             for args = (loop for i below n collect (intern (format nil "A~D" i)))
             collect `(defun ,(intern (format nil "CALL~D" n)) (f ,@args)
                        ;; A builtin is a Lisp function. Test that first:
                        ;; see PY-TYPE-OF on the cost of structure tests.
                        (cond ((functionp f) (funcall f ,@args))
                              ((and (py-function-p f) (py-function-simple f)
                                    (= ,n (py-function-positional f)))
                               (funcall (py-function-code f) ,@args))
                              (t (py-call f ,@args)))))
     (defparameter +fixed-calls+
       (vector ,@(loop for n from 0 to max collect `#',(intern (format nil "CALL~D" n)))))))

(define-fixed-calls 8)

(defun direct-code (f n)
  "The native code of F when a call with N positional arguments needs no binding."
  (and (not (functionp f)) (py-function-p f) (py-function-simple f) (= n (py-function-positional f))
       (py-function-code f)))

(defun direct-call (homes)
  ;; Call a plain Python function's native code from this call site, so
  ;; the runtime samples it here, profiles the callee and promotes it.
  ;; Everything else takes the general call path.
  (let* ((n (length (cdr homes)))
         (code (invoke #'direct-code (car homes) (literal n)))
         (dst (home)) (slow (label)) (done (label)))
    (emit :branch-nil code slow)
    (emit :copy dst (apply #'result :invoke code (cdr homes)))
    (emit :jump done)
    (emit :label slow)
    (emit :copy dst (apply #'invoke (svref +fixed-calls+ n) homes))
    (emit :label done)
    dst))

;;; obj.m(args) without allocating a bound method in the common case:
;;; a method found on the type that the instance does not shadow. Each
;;; call site remembers the method it found for the last type it saw.

(defun site-method (object name cache)
  "What the type of OBJECT has for NAME, or the unbound marker. CACHE
is this call site's vector of a type, the epoch and the answer."
  (let ((type (py-type-of object)))
    (if (and (eq (svref cache 0) type) (eql (svref cache 1) *method-epoch*))
        (svref cache 2)
        ;; Classes, modules and super objects look attributes up elsewhere.
        (let ((attr (if (or (subtype-p type (bt "type")) (eq type (bt "module")) (eq type (bt "super")))
                        +unbound+
                        (type-lookup type name))))
          ;; On an instance of a class derived from a builtin type, a
          ;; builtin method takes the value the instance carries.
          ;; So does an object of a C type derived from one, which
          ;; arrives with its value.
          (when (and (native-method-p attr) (native-method-value-type attr)
                     (or (null (py-type-native type)) (py-type-foreign type)))
            (let ((fn (native-method-fn attr)))
              (setf attr (native-method (native-method-name attr)
                                        (lambda (self &rest args) (apply fn (native-value self) args))))))
          (setf (svref cache 0) type (svref cache 1) *method-epoch* (svref cache 2) attr)
          attr))))

(defun shadowed-p (object name)
  (and (py-object-p object) (py-object-dict object)
       (nth-value 1 (gethash name (py-object-dict object)))))

(defmacro define-attribute-calls (max)
  `(progn
     ,@(loop for n from 0 to max
             for args = (loop for i below n collect (intern (format nil "A~D" i)))
             collect `(defun ,(intern (format nil "CALL-ATTRIBUTE~D" n)) (object name cache ,@args)
                        (let ((attr (site-method object name cache)))
                          (cond ((native-method-p attr) (funcall (native-method-fn attr) object ,@args))
                                ((and (py-function-p attr) (not (shadowed-p object name)))
                                 (call-function attr object ,@args))
                                (t (py-call (py-getattr object name) ,@args))))))
     (defparameter +attribute-calls+
       (vector ,@(loop for n from 0 to max
                       collect `#',(intern (format nil "CALL-ATTRIBUTE~D" n)))))))

(define-attribute-calls 4)

(defun call-attribute (object name &rest args)
  "Call a method by name from the runtime."
  (apply #'py-call (py-getattr object name) args))

(defun call-attribute-site (object name cache &rest args)
  (let ((attr (site-method object name cache)))
    (cond ((native-method-p attr) (apply (native-method-fn attr) object args))
          ((and (py-function-p attr) (not (shadowed-p object name)))
           (apply #'call-function attr object args))
          (t (apply #'py-call (py-getattr object name) args)))))

(defun call-with-spec (f spec &rest values)
  ;; SPEC lists each argument's kind: :POSITIONAL, :STAR, :DOUBLE-STAR
  ;; or a keyword name string.
  (let ((positional nil) (keywords nil))
    (loop for kind in spec for value in values do
      (cond ((eq kind :positional) (push value positional))
            ((eq kind :star) (dolist (x (iterate-list value)) (push x positional)))
            ((eq kind :double-star)
             (unless (py-dict-p value)
               (unless (and (py-object-p value) (special-method value "keys"))
                 (type-fail "argument after ** must be a mapping, not ~A" (type-name value)))
               (let ((d (make-dict))) (update-dict d value) (setf value d)))
             (dict-each value (lambda (k v)
                                (unless (stringp k) (type-fail "keywords must be strings"))
                                (when (assoc k keywords :test #'string=)
                                  (type-fail "~A() got multiple values for keyword argument '~A'"
                                             (if (py-function-p f)
                                                 (format nil "~A.~A" (py-function-module f) (py-function-qualname f))
                                                 (py-getattr f "__name__" "function"))
                                             k))
                                (push (cons k v) keywords))))
            (t (push (cons kind value) keywords))))
    (call-general f (nreverse positional) (nreverse keywords))))

(defun call-expression (node)
  (destructuring-bind (function args) (cddr node)
    (let ((simple (every (lambda (a) (eq (car a) :positional)) args)))
      (cond
        ;; super() with no arguments uses the implicit __class__ cell and
        ;; the first argument of the enclosing function.
        ((and (eq (car function) :name) (string= (third function) "super") (null args)
              (eq (name-kind *scope* "super") :global)
              (eq (name-kind *scope* "__class__") :free))
         (let ((first (first-parameter node)))
           (invoke #'zero-argument-super (result :car (variable-home "__class__" node)) first)))
        ;; globals(), and locals() or vars() outside a function, are the
        ;; live namespace being compiled into.
        ((and (eq (car function) :name) (null args)
              (member (third function) '("globals" "locals" "vars") :test #'string=)
              (eq (name-kind *scope* (third function)) :global)
              (or (string= (third function) "globals") (member (scope-kind *scope*) '(:module :class))))
         (if (and (eq (scope-kind *scope*) :class) (string/= (third function) "globals"))
             (invoke #'class-locals (variable-home ".ns" node))
             (invoke #'namespace-proxy (literal *globals*) (constant :t))))
        ;; locals() or vars() in a function: a dict of the names bound now.
        ((and (eq (car function) :name) (null args)
              (member (third function) '("locals" "vars") :test #'string=)
              (eq (name-kind *scope* (third function)) :global)
              (not (member (scope-kind *scope*) '(:module :class))))
         (let* ((bound (loop for name being the hash-keys of (scope-bound *scope*)
                             when (and (char/= (char name 0) #\.)
                                       (member (name-kind *scope* name) '(:local :cell)))
                               collect name))
                ;; Parameters first, in order, then the other names.
                (names (append (remove-if-not (lambda (n) (member n bound :test #'string=)) *parameters*)
                               (sort (remove-if (lambda (n) (member n *parameters* :test #'string=)) bound)
                                     #'string<))))
           (apply #'invoke #'locals-dict
                  (loop for name in names
                        collect (literal name)
                        collect (if (eq (name-kind *scope* name) :cell)
                                    (result :car (variable-home name node))
                                    (variable-home name node))))))
        ;; exec(x) and eval(x) with no namespace use this module's.
        ((and simple (eq (car function) :name) (= (length args) 1)
              (member (third function) '("exec" "eval") :test #'string=)
              (eq (name-kind *scope* (third function)) :global))
         (invoke (if (string= (third function) "exec") #'py-exec #'py-eval)
                 (expression (second (first args)))
                 (invoke #'namespace-proxy (literal *globals*) (constant :t))))
        ((and simple (eq (car function) :attr))
         (let* ((object (expression (second (cdr function))))
                (values (operands (mapcar #'second args))))
           (apply #'invoke (if (< (length values) (length +attribute-calls+))
                                   (svref +attribute-calls+ (length values))
                                   #'call-attribute-site)
                  object (literal (fourth function)) (literal (vector nil nil nil)) values)))
        (simple
         (let ((homes (operands (cons function (mapcar #'second args)))))
           (if (< (length args) (length +fixed-calls+))
               (direct-call homes)
               (apply #'invoke #'py-call homes))))
        (t
         (let ((homes (operands (cons function (mapcar (lambda (a) (car (last a))) args)))))
           (apply #'invoke #'call-with-spec (car homes)
                  (literal (mapcar (lambda (a) (if (eq (car a) :keyword) (second a) (car a))) args))
                  (cdr homes))))))))

(defvar *first-parameter* nil)

(defun first-parameter (node)
  (unless *first-parameter* (py-error-at node "RuntimeError" "super(): no arguments"))
  (let ((name *first-parameter*))
    (load-name name node)))

(defun py-error-at (node type message)
  (declare (ignore node))
  (py-error type message))

(defun zero-argument-super (class self)
  (when (eq class +unbound+) (py-error "RuntimeError" "super(): empty __class__ cell"))
  (py-super class self))

;;; Assignment targets

(defun assign (target value)
  (ecase (car target)
    (:name (store-name (third target) value target))
    (:attr (invoke #'py-setattr (expression (third target)) (literal (fourth target)) value))
    (:subscript (destructuring-bind (x key) (operands (list (third target) (fourth target)))
                  (invoke #'set-item x key value)))
    ((:tuple :list)
     (let* ((items (third target))
            (star (position :starred items :key #'car))
            (values (if star
                        (invoke #'unpack-star value (literal star) (literal (- (length items) star 1)))
                        (invoke #'unpack value (literal (length items))))))
       (when (and star (find :starred items :key #'car :start (1+ star)))
         (fail-at target "multiple starred expressions in assignment"))
       (loop for item in items for i from 0 do
         (assign (if (eq (car item) :starred) (third item) item)
                 (invoke #'svref values (literal i))))))
    (:starred (fail-at target "starred assignment target must be in a list or tuple"))))

;;; Functions

(defun docstring (body)
  (let ((first (first body)))
    (when (and (eq (car first) :expr) (eq (car (third first)) :const) (stringp (third (third first))))
      (third (third first)))))

(defun make-function (node name params body decorators)
  ;; Evaluate decorators and defaults in the enclosing scope, compile the
  ;; body as a native closure, then wrap it in a Python function object.
  (let* ((decorator-homes (mapcar #'expression decorators))
         (positional (remove-if-not (lambda (p) (eq (car p) :positional)) params))
         (kwonly (remove-if-not (lambda (p) (eq (car p) :keyword)) params))
         (star (find :star params :key #'car))
         (dstar (find :double-star params :key #'car))
         (defaults (remove nil (mapcar #'third positional)))
         (default-homes (mapcar #'expression defaults))
         (kw-defaults (remove-if-not #'third kwonly))
         (kw-homes (mapcar (lambda (p) (expression (third p))) kw-defaults))
         (scope (node-scope node))
         (qualname (qualify-name name))
         (ordered (append positional kwonly (when star (list star)) (when dstar (list dstar))))
         (generator (and (scope-generator scope)
                         (if (and (not (eq (car node) :lambda)) (simple-yield-body-p body)) :fast :thread)))
         (flavor (and (eq (car node) :def) (eq (car (last node)) :async)
                      (if (contains-plain-yield-p body) :async-generator :coroutine)))
         (code (let ((*qualname* (body-qualname name qualname))
                     (*scope* scope)
                     (*first-parameter* (second (first params)))
                     (*parameters* (mapcar #'second params))
                     (*core-name* (intern qualname :keyword)))
                 (closure (length ordered)
                          (lambda ()
                            (with-function-frame (:function)
                              (if (eq generator :fast)
                                  (generator-setup scope ordered body qualname flavor)
                                  (function-body scope ordered body)))))))
         (template (make-py-function
                    :name name :qualname qualname :positional (length positional)
                    :names (coerce (mapcar #'second (append positional kwonly)) 'simple-vector)
                    :kwonly (mapcar #'second kwonly)
                    ;; True, and the names of *args and **kwargs for introspection.
                    :star (and star (second star)) :dstar (and dstar (second dstar))
                    :simple (and (null kwonly) (null star) (null dstar) (null defaults))
                    :module *module-name* :doc (and (not (eq (car node) :lambda)) (docstring body))
                    :generator generator :flavor flavor))
         (function (apply #'invoke #'instantiate-function (literal template) code
                          (literal (mapcar #'second kw-defaults)) (literal (length defaults))
                          (append default-homes kw-homes))))
    (dolist (d (reverse decorator-homes) function)
      (setf function (invoke #'call1 d function)))))

(defun qualify-name (name)
  (cond ((null *qualname*) name)
        ;; Directly inside a hidden function that stands in a class body.
        ((consp *qualname*) (format nil "~A.~A" (cdr *qualname*) name))
        ((eq (scope-kind *scope*) :class) (format nil "~A.~A" *qualname* name))
        (t (format nil "~A.<locals>.~A" *qualname* name))))

(defun body-qualname (name qualname)
  "What *QUALNAME* is inside the function NAME. A function the parser
made up, whose name starts with a dot, does not show in the qualified
names of what it defines."
  (cond ((not (and (plusp (length name)) (char= (char name 0) #\.))) qualname)
        ((and (stringp *qualname*) (eq (scope-kind *scope*) :class)) (cons :class *qualname*))
        (t *qualname*)))

(defun instantiate-function (template code kw-names ndefaults &rest values)
  (let ((f (copy-py-function template)))
    (setf (py-function-code f) code
          (py-function-defaults f) (when (plusp ndefaults) (coerce (subseq values 0 ndefaults) 'simple-vector))
          (py-function-kwdefaults f) (mapcar #'cons kw-names (nthcdr ndefaults values))
          (py-function-dict f) nil)
    (when (eq (py-function-generator f) :thread)
      (setf (py-function-code f) (generator-wrapper code (py-function-qualname f) (py-function-flavor f))))
    f))

(defun function-body (scope params body)
  ;; Parameters arrive in homes 0..N-1. Bind them, create cells for
  ;; captured locals, and give other locals the unbound marker.
  (loop for p in params for i from 0 for name = (second p) do
    (bind-local name (if (eq (name-kind scope name) :cell) (result :cons i (literal nil)) i)))
  (initialize-locals scope (mapcar #'second params))
  (setf (frame-saved-location *frame*) (result :car (constant :location)))
  (statements body)
  (function-return (result :nil)))

(defun initialize-locals (scope exclude)
  (loop for name being the hash-keys of (scope-bound scope)
        unless (member name exclude :test #'string=)
          do (case (name-kind scope name)
               (:local (bind-local name (copy-home (constant :unbound))))
               (:cell (bind-local name (result :cons (constant :unbound) (literal nil)))))))

(defun function-return (value)
  ;; Restore the caller's location so its next error is reported there.
  (when (frame-exits *frame*)
    ;; Run the enclosing inline cleanups first.
    (let ((record (first (frame-exits *frame*))))
      (emit :cell-store (exit-record-value record) value)
      (exit-through record :return)
      (return-from function-return value)))
  (when (frame-generator *frame*)
    ;; A finished state machine: mark it done and report the value.
    (emit :cell-store (variable-home ".state" nil) (literal -1))
    (emit :cell-store (constant :location) (frame-saved-location *frame*))
    (emit :return (invoke #'finish-generator value))
    (return-from function-return value))
  (if (eq (frame-kind *frame*) :function)
      (progn
        (emit :cell-store (constant :location) (frame-saved-location *frame*))
        (emit :return value))
      (emit :return (invoke #'return-signal value)))
  value)

;;; Generators as native state machines. The setup function puts every
;;; local in a cell and returns a generator holding a resume function of
;;; (SENT THROWN). Each resumption enters the resume function afresh and
;;; jumps on the saved state to the code after the last yield.

(defvar *hidden-count* 0)

(defun hidden-cell ()
  ;; A cell allocated by the setup function, which encloses this resume
  ;; function, so it survives between resumptions.
  (let ((name (format nil ".hidden~D" (incf *hidden-count*))))
    (let ((*body* (evergreen.core::builder-parent *body*)))
      (bind-local name (result :cons (literal nil) (literal nil))))
    (variable-home name nil)))

(defun generator-setup (scope params body qualname &optional flavor)
  (loop for p in params for i from 0 for name = (second p) do
    (bind-local name (if (eq (name-kind scope name) :cell) (result :cons i (literal nil)) i)))
  (initialize-locals scope (mapcar #'second params))
  (let ((state (result :cons (literal 0) (literal nil)))
        (handlers (yielding-handler-p body)))
    (bind-local ".state" state)
    ;; See GUARDED-STEP: the current inline handler, the exception it
    ;; receives and the exception being handled.
    (when handlers
      (bind-local ".handler" (result :cons (literal nil) (literal nil)))
      (bind-local ".exception" (result :cons (literal nil) (literal nil)))
      (bind-local ".handling" (result :cons (literal nil) (literal nil))))
    (let ((step (closure 2 (lambda ()
                             (with-function-frame (:function)
                               (resume-body (lambda () (statements body))))))))
      (let ((generator
              (if (or handlers (contains-yield-from-p body))
                  (invoke #'make-fast-generator step (literal qualname) state
                          (invoke #'vector state
                                  (if handlers (variable-home ".handler" nil) (literal nil))
                                  (if handlers (variable-home ".exception" nil) (literal nil))
                                  (if handlers (variable-home ".handling" nil) (literal nil))))
                  (invoke #'make-fast-generator step (literal qualname) state))))
        (if flavor (invoke #'with-flavor generator (literal flavor)) generator)))))

(defun resume-body (generate)
  (setf (frame-generator *frame*) (list :points)
        (frame-saved-location *frame*) (result :car (constant :location)))
  (let ((start (label)) (dispatch (label)))
    (emit :jump dispatch)
    (emit :label start)
    (funcall generate)
    (function-return (result :nil))
    (emit :label dispatch)
    (let ((state (result :car (variable-home ".state" nil))))
      (dolist (point (cdr (frame-generator *frame*)))
        (emit :branch-eq state (literal (car point)) (cdr point)))
      (emit :jump start))
    (result :nil)))

(defun entry-point ()
  "A new state of this state machine and the label its dispatch jumps to."
  (let* ((points (frame-generator *frame*)) (k (length points)) (l (label)))
    (setf (cdr points) (cons (cons k l) (cdr points)))
    (values k l)))

(defun suspend (value)
  ;; Save the resumption point, return VALUE to the caller and continue
  ;; here on the next entry.
  (multiple-value-bind (k resume) (entry-point)
    (emit :cell-store (variable-home ".state" nil) (literal k))
    (emit :cell-store (constant :location) (frame-saved-location *frame*))
    (emit :return value)
    (emit :label resume)))

(defun yield-point (value)
  ;; The sent value is argument 0. Argument 1 is an exception to raise.
  (suspend value)
  (let ((ok (label)))
    (emit :branch-nil 1 ok)
    (invoke #'raise-in-generator 1)
    (emit :label ok))
  (copy-home 0))

(defun yield-from-point (iterable)
  (let ((cell (hidden-cell)) (step (home)) (top (label)) (more (label)) (done (label)))
    (emit :cell-store cell (invoke #'py-iter iterable))
    (emit :copy step (invoke #'delegate-step (result :car cell) (result :nil) (result :nil) (literal t)))
    (emit :label top)
    (emit :branch-nil (invoke #'return-signal-p step) more)
    (emit :jump done)
    (emit :label more)
    (suspend step)
    (emit :copy step (invoke #'delegate-step (result :car cell) 0 1 (result :nil)))
    (emit :jump top)
    (emit :label done)
    (invoke #'return-signal-value step)))

;;; Comprehensions run as a nested native function that receives the
;;; outermost iterable, as in CPython.

(defun generator-expression (node)
  ;; The outermost iterable is evaluated now, as in CPython. Everything
  ;; else runs lazily in a state machine.
  (let* ((generators (fourth node))
         (scope (node-scope node))
         (iterable (expression (second (first generators))))
         (qualname (qualify-name "<genexpr>"))
         (code (let ((*scope* scope) (*qualname* qualname) (*parameters* nil)
                     (*core-name* (intern qualname :keyword)))
                 (closure 1
                          (lambda ()
                            (with-function-frame (:function)
                              (bind-local ".0" (result :cons 0 (literal nil)))
                              (initialize-locals scope nil)
                              (bind-local ".state" (result :cons (literal 0) (literal nil)))
                              (invoke #'make-fast-generator
                                      (closure 2 (lambda ()
                                                   (with-function-frame (:function)
                                                     (resume-body
                                                      (lambda () (generator-loops node generators 0))))))
                                      (literal "<genexpr>") (variable-home ".state" nil))))))))
    (invoke #'call1 code (invoke #'py-iter iterable))))

(defun generator-loops (node generators index)
  (if (null generators)
      (yield-point (expression (third node)))
      (destructuring-bind (target iter ifs) (first generators)
        (let ((cell (hidden-cell)) (top (label)) (end (label)))
          (emit :cell-store cell (if (zerop index)
                                     (result :car (variable-home ".0" nil))
                                     (invoke #'py-iter (expression iter))))
          (emit :label top)
          (emit :poll)
          (let ((item (invoke #'py-next (result :car cell))))
            (emit :branch-eq item (literal +stop+) end)
            (assign target item)
            (dolist (test ifs) (branch-false test top))
            (generator-loops node (rest generators) (1+ index))
            (emit :jump top)
            (emit :label end))))))

(defun comprehension (node)
  (let* ((kind (car node))
         (generators (if (eq kind :dictcomp) (fifth node) (fourth node)))
         (scope (node-scope node))
         (iterable (expression (second (first generators))))
         (qualname (qualify-name (ecase kind (:listcomp "<listcomp>") (:setcomp "<setcomp>")
                                   (:dictcomp "<dictcomp>") (:genexp "<genexpr>"))))
         (code (let ((*scope* scope) (*qualname* qualname) (*parameters* nil)
                     (*core-name* (intern qualname :keyword)))
                 (closure 1
                          (lambda ()
                            (with-function-frame (:function)
                              (initialize-locals scope nil)
                              (setf (frame-saved-location *frame*) (result :car (constant :location)))
                              (let ((accumulator
                                      (ecase kind
                                        ((:listcomp :genexp) (invoke #'py-list))
                                        (:setcomp (invoke #'set-of))
                                        (:dictcomp (invoke #'make-dict)))))
                                (comprehension-loops node generators 0 accumulator)
                                (function-return accumulator))))))))
    (let ((value (invoke #'call1 code iterable)))
      (if (eq kind :genexp) (invoke #'py-iter value) value))))

(defun comprehension-loops (node generators index accumulator)
  (if (null generators)
      (ecase (car node)
        ((:listcomp :genexp) (invoke #'list-append accumulator (expression (third node))))
        (:setcomp (invoke #'set-add accumulator (expression (third node))))
        (:dictcomp (destructuring-bind (key value) (operands (list (third node) (fourth node)))
                     (invoke #'dict-set accumulator key value))))
      (destructuring-bind (target iter ifs) (first generators)
        (let ((iterator (invoke #'py-iter (if (zerop index) 0 (expression iter))))
              (top (label)) (end (label)))
          (emit :label top)
          (emit :poll)
          (let ((item (invoke #'py-next iterator)))
            (emit :branch-eq item (literal +stop+) end)
            (assign target item)
            (dolist (test ifs) (branch-false test top))
            (comprehension-loops node (rest generators) (1+ index) accumulator)
            (emit :jump top)
            (emit :label end))))))

;;; Statements

(defun statements (list)
  (dolist (s list) (statement s)))

(defun mark-location (node)
  (emit :cell-store (constant :location) (literal (location-text (second node)))))

(defun statement (node)
  (destructuring-bind (kind loc &rest fields) node
    (declare (ignorable loc))
    (mark-location node)
    (ecase kind
      (:expr (expression (first fields)))
      (:assign (let ((value (expression (second fields))))
                 (if (cdr (first fields))
                     (let ((v (copy-home value))) (dolist (target (first fields)) (assign target v)))
                     (assign (first (first fields)) value))))
      (:augassign (augmented-assignment node))
      (:annassign (when (third fields) (assign (first fields) (expression (third fields)))))
      (:pass)
      (:break (compile-break node))
      (:continue (compile-continue node))
      (:return (function-return (if (first fields) (expression (first fields)) (result :nil))))
      (:global) (:nonlocal)
      (:if (destructuring-bind (test body orelse) fields
             (let ((no (label)) (done (label)))
               (branch-false test no)
               (statements body)
               (emit :jump done)
               (emit :label no)
               (statements orelse)
               (emit :label done))))
      (:while (while-loop fields))
      (:for (for-loop fields))
      (:def (destructuring-bind (name params body decorators &optional async) fields
              (declare (ignore async))
              (store-name name (make-function node name params body decorators) node)))
      (:class (class-definition node))
      (:raise (destructuring-bind (exception cause) fields
                (if exception
                    (invoke #'raise-statement (expression exception) (if cause (expression cause) (literal +unbound+)))
                    (invoke #'reraise))))
      (:try (try-statement node))
      (:with (with-statement node))
      (:assert (destructuring-bind (test message) fields
                 (let ((ok (label)))
                   (branch-true test ok)
                   (invoke #'assertion-failed (if message (expression message) (literal +unbound+)))
                   (emit :label ok))))
      (:del (dolist (target (first fields)) (delete-target target)))
      (:import (dolist (entry (first fields))
                 (destructuring-bind (dotted . alias) entry
                   (let ((module (invoke #'import-module (literal dotted))))
                     (cond (alias (store-name alias module node))
                           ;; import a.b binds a, the top package.
                           ((find #\. dotted)
                            (let ((top (subseq dotted 0 (position #\. dotted))))
                              (store-name top (invoke #'import-module (literal top)) node)))
                           (t (store-name dotted module node)))))))
      (:from (destructuring-bind (module names level) fields
               (let ((m (invoke #'import-module (literal (absolute-module-name module level)))))
                 (if (eq names :all)
                     (invoke #'import-all m (literal *globals*))
                     (loop for (name . alias) in names
                           do (store-name (or alias name) (invoke #'import-from m (literal name)) node)))))))))

(defun absolute-module-name (module level)
  "The module that from .MODULE import names, LEVEL dots deep, in the
module being compiled."
  (if (zerop level)
      module
      (let* ((package-p (let ((n (length *source-name*)))
                          (and (>= n 11) (string= *source-name* "__init__.py" :start1 (- n 11)))))
             (parts (loop with start = 0
                          for dot = (position #\. *module-name* :start start)
                          collect (subseq *module-name* start dot)
                          while dot do (setf start (1+ dot))))
             (drop (+ (1- level) (if package-p 0 1))))
        (when (> drop (length parts))
          (syntax-fail 0 0 "attempted relative import beyond top-level package"))
        (let ((base (format nil "~{~A~^.~}" (butlast parts drop))))
          (cond ((zerop (length module))
                 (when (zerop (length base))
                   (syntax-fail 0 0 "attempted relative import with no known parent package"))
                 base)
                ((zerop (length base)) module)
                (t (format nil "~A.~A" base module)))))))

(defun delete-target (target)
  (ecase (car target)
    (:name (delete-name (third target) target))
    (:attr (invoke #'py-delattr (expression (third target)) (literal (fourth target))))
    (:subscript (destructuring-bind (x key) (operands (list (third target) (fourth target)))
                  (invoke #'delete-item x key)))
    ((:tuple :list) (mapc #'delete-target (third target)))))

(defun augmented-assignment (node)
  (destructuring-bind (target op value) (cddr node)
    (flet ((combine (old new)
             (cond ((string= op "+") (arithmetic :add old new (inplace-function "+")))
                   ((string= op "-") (arithmetic :sub old new (inplace-function "-")))
                   (t (invoke (inplace-function op) old new)))))
      (ecase (car target)
        (:name (let* ((old (load-name (third target) target))
                      (old (if (walrus-inside-p value) (copy-home old) old)))
                 (store-name (third target) (combine old (expression value)) target)))
        (:attr (let* ((object (expression (third target)))
                      (old (invoke #'py-getattr object (literal (fourth target)))))
                 (invoke #'py-setattr object (literal (fourth target)) (combine old (expression value)))))
        (:subscript (destructuring-bind (x key) (operands (list (third target) (fourth target)))
                      (let ((old (invoke #'get-item x key)))
                        (invoke #'set-item x key (combine old (expression value))))))))))

(defun compile-break (node)
  (let ((loop (frame-loop *frame*)))
    (cond (loop (leave-to +break+ loop (loop-labels-break loop)))
          ((frame-outer-loop *frame*) (emit :return (literal +break+)))
          (t (fail-at node "'break' outside loop")))))

(defun compile-continue (node)
  (let ((loop (frame-loop *frame*)))
    (cond (loop (leave-to +continue+ loop (loop-labels-continue loop)))
          ((frame-outer-loop *frame*) (emit :return (literal +continue+)))
          (t (fail-at node "'continue' not properly in loop")))))

(defun leave-to (kind loop target)
  ;; Leaving an inline finally or with runs its cleanup first, which
  ;; then repeats the break or continue outside it.
  (if (eq (frame-exits *frame*) (loop-labels-exits loop))
      (progn (unless (eql (frame-handler *frame*) (loop-labels-handler loop))
               (store-handler (loop-labels-handler loop)))
             (emit :jump target))
      (exit-through (first (frame-exits *frame*)) kind)))

(defun while-loop (fields)
  (destructuring-bind (test body orelse) fields
    (let ((top (label)) (exit (label)) (done (label)))
      (emit :label top)
      (emit :poll)
      (branch-false test exit)
      (let ((outer (frame-loop *frame*)))
        (setf (frame-loop *frame*) (loop-labels done top))
        (statements body)
        (setf (frame-loop *frame*) outer))
      (emit :jump top)
      (emit :label exit)
      (statements orelse)
      (emit :label done))))

(defun suspends-p (body)
  "True when BODY can suspend this state machine, losing native homes."
  (and (frame-generator *frame*) (contains-yield-p body)))

(defun for-loop (fields)
  (destructuring-bind (target iter body orelse) fields
    (let ((counted (and (eq (car iter) :call) (eq (car (third iter)) :name)
                        (string= (third (third iter)) "range")
                        (<= 1 (length (fourth iter)) 2)
                        (every (lambda (a) (eq (car a) :positional)) (fourth iter))
                        (eq (car target) :name))))
      (cond ((not counted) (iterator-loop target (expression iter) body orelse))
            ((suspends-p body) (suspending-range-loop target iter body orelse))
            (t (range-loop target iter body orelse))))))

(defun suspending-range-loop (target call body orelse)
  ;; As RANGE-LOOP, for a body that suspends this state machine: the
  ;; counter and limit live in cells and the body is compiled once. A
  ;; rebound range, or bounds that are not small integers, iterate.
  (let* ((function (expression (third call)))
         (bounds (operands (mapcar #'second (fourth call))))
         (start (if (cdr bounds) (first bounds) (constant :zero)))
         (stop (car (last bounds)))
         (counter (hidden-cell)) (limit (hidden-cell)) (iterator (hidden-cell))
         (item (home))
         (counted (label)) (general (label)) (top (label)) (count (label)) (have (label))
         (exit (label)) (done (label)))
    (emit :branch-eq function (literal +builtin-range+) counted)
    (emit :jump general)
    (emit :label counted)
    (fixnum-guard (list start stop) general)
    (emit :cell-store counter start)
    (emit :cell-store limit stop)
    (emit :cell-store iterator (result :nil))
    (emit :jump top)
    (emit :label general)
    (emit :cell-store iterator (invoke #'py-iter (apply #'invoke #'call-range function bounds)))
    (emit :label top)
    (emit :poll)
    (let ((it (result :car iterator)))
      (emit :branch-nil it count)
      (emit :copy item (invoke #'py-next it))
      (emit :branch-eq item (literal +stop+) exit)
      (emit :jump have))
    (emit :label count)
    (let ((i (result :car counter)))
      (emit :branch-real-ge i (result :car limit) exit)
      (emit :cell-store counter (result :add i (literal 1)))
      (emit :copy item i))
    (emit :label have)
    (assign target item)
    (loop-body body top done)
    (emit :jump top)
    (emit :label exit)
    (statements orelse)
    (emit :label done)))

(defun iterator-loop (target iterable body orelse)
  (let* ((cell (and (suspends-p body) (hidden-cell)))
         (iterator (invoke #'py-iter iterable))
         (top (label)) (exit (label)) (done (label)))
    (when cell (emit :cell-store cell iterator))
    (emit :label top)
    (emit :poll)
    (let ((item (invoke #'py-next (if cell (result :car cell) iterator))))
      (emit :branch-eq item (literal +stop+) exit)
      (assign target item))
    (loop-body body top done)
    (emit :jump top)
    (emit :label exit)
    (statements orelse)
    (emit :label done)))

(defun loop-body (body continue break)
  (let ((outer (frame-loop *frame*)))
    (setf (frame-loop *frame*) (loop-labels break continue))
    (statements body)
    (setf (frame-loop *frame*) outer)))

(defun range-loop (target call body orelse)
  ;; for i in range(a, b) counts in a native register when range is the
  ;; builtin and both bounds are small integers. Otherwise it iterates.
  (let* ((args (mapcar #'second (fourth call)))
         (function (expression (third call)))
         (bounds (operands args))
         (start (if (cdr bounds) (first bounds) (constant :zero)))
         (stop (car (last bounds)))
         (general (label)) (exit (label)) (done (label)) (top (label)) (next (label))
         (fast (label)))
    (emit :branch-eq function (literal +builtin-range+) fast)
    (emit :jump general)
    (emit :label fast)
    (fixnum-guard (list start stop) general)
    (let ((i (copy-home start)) (limit (copy-home stop)) (one (literal 1)))
      (emit :label top)
      (emit :poll)
      (emit :branch-real-ge i limit exit)
      (assign target i)
      (loop-body body next done)
      (emit :label next)
      (emit :add i i one)
      (emit :jump top))
    (emit :label general)
    (let ((iterable (apply #'invoke #'call-range function bounds)))
      (let ((iterator (invoke #'py-iter iterable)) (gtop (label)))
        (emit :label gtop)
        (emit :poll)
        (let ((item (invoke #'py-next iterator)))
          (emit :branch-eq item (literal +stop+) exit)
          (assign target item))
        (loop-body body gtop done)
        (emit :jump gtop)))
    (emit :label exit)
    (statements orelse)
    (emit :label done)))


(defun call-range (function &rest bounds) (apply #'py-call function bounds))

;;; Regions: try and with bodies are native closures called by a runtime
;;; helper. They return +NORMAL+ after falling off the end, or a marker
;;; for break, continue or return that the caller acts on.

(defun region (body)
  (let ((outer-loop (or (frame-loop *frame*) (frame-outer-loop *frame*)))
        (kind (frame-kind *frame*)))
    (declare (ignorable kind))
    (closure 0 (lambda ()
                 (with-function-frame (:region :outer-loop outer-loop)
                   (statements body)
                   (literal +normal+))))))

(defun handler-region (handlers)
  ;; One closure receives the exception and tries each clause in order.
  (let ((outer-loop (or (frame-loop *frame*) (frame-outer-loop *frame*))))
    (closure 1 (lambda ()
                 (with-function-frame (:region :outer-loop outer-loop)
                   (let ((exception 0))
                     (dolist (handler handlers)
                       (destructuring-bind (hloc type name body) handler
                         (let ((next (label)))
                           (when type
                             (emit :branch-eq (invoke #'exception-matches exception (expression type))
                                   (constant :false) next))
                           (when name (store-name name exception (list :name hloc name)))
                           (statements body)
                           (when name
                             (if (eq (name-kind *scope* name) :global)
                                 (invoke #'clear-global (literal (global-cell name)))
                                 (store-name name (constant :unbound) (list :name hloc name))))
                           (emit :return (literal +normal+))
                           (emit :label next))))
                     (literal +unhandled+)))))))

(defun clear-global (cell) (setf (car cell) +unbound+) nil)


(defun after-region (value)
  ;; Act on the marker the region returned.
  (let ((done (label)) (brk (label)) (cont (label)))
    (emit :branch-eq value (constant :normal) done)
    (emit :branch-eq value (literal +break+) brk)
    (emit :branch-eq value (literal +continue+) cont)
    ;; A return signal.
    (if (eq (frame-kind *frame*) :function)
        (function-return (invoke #'return-signal-value value))
        (emit :return value))
    (emit :label brk)
    (if (or (frame-loop *frame*) (frame-outer-loop *frame*))
        (compile-break nil)
        (emit :jump done))
    (emit :label cont)
    (if (or (frame-loop *frame*) (frame-outer-loop *frame*))
        (compile-continue nil)
        (emit :jump done))
    (emit :label done)))

(defun inline-p (node)
  "True when NODE is a try or with this state machine can suspend in."
  (and (frame-generator *frame*) (contains-yield-p node)))

(defun try-statement (node)
  (when (inline-p node) (return-from try-statement (inline-try node)))
  (destructuring-bind (body handlers orelse final) (cddr node)
    (let* ((body-code (region body))
           (handler-code (if handlers (handler-region handlers) (result :nil)))
           (else-code (if orelse (region orelse) (result :nil)))
           (final-code (if final (region final) (result :nil))))
      (after-region (invoke #'run-try body-code handler-code else-code final-code)))))

(defun with-statement (node)
  (destructuring-bind (items body) (cddr node)
    (let ((item (first items)))
      (if (cdr items)
          ;; with a, b: is with a: with b:
          (with-statement (list :with (second node) (list item)
                                (list (list :with (second node) (rest items) body))))
          (if (inline-p node)
              (inline-with node item body)
          (let* ((manager (expression (car item)))
                 (outer-loop (or (frame-loop *frame*) (frame-outer-loop *frame*)))
                 (code (closure 1 (lambda ()
                                    (with-function-frame (:region :outer-loop outer-loop)
                                      (when (cdr item) (assign (cdr item) 0))
                                      (statements body)
                                      (literal +normal+))))))
            (after-region (invoke #'run-with manager code))))))))

;;; try and with inside a state machine are compiled inline, so a yield
;;; can suspend anywhere in them. An exception leaves the resume
;;; function. GUARDED-STEP catches it and reenters at the state stored
;;; in .HANDLER, with the exception in .EXCEPTION. Leaving a protected
;;; block any other way records why in a hidden cell and jumps to its
;;; cleanup, which then repeats the exit outside the block.

(defstruct exit-record why value label handler exits uses)

(defun inline-try (node)
  (destructuring-bind (body handlers orelse final) (cddr node)
    (flet ((guarded ()
             (if handlers
                 (inline-except body handlers orelse)
                 (statements body))))
      (if final
          (protected #'guarded (lambda () (statements final)))
          (guarded)))))

(defun inline-except (body handlers orelse)
  (let ((outer (frame-handler *frame*)) (done (label)))
    (multiple-value-bind (k entry) (entry-point)
      (store-handler k)
      (statements body)
      (store-handler outer)
      (statements orelse)
      (emit :jump done)
      (emit :label entry)
      (store-handler outer)
      (let ((e (hidden-cell)) (prior (hidden-cell)) (handling (variable-home ".handling" nil)))
        (emit :cell-store e (result :car (variable-home ".exception" nil)))
        (dolist (handler handlers)
          (destructuring-bind (hloc type name hbody) handler
            (let ((next (label)) (target (list :name hloc name)))
              (when type
                (emit :branch-eq (invoke #'exception-matches (result :car e) (expression type))
                      (constant :false) next))
              (emit :cell-store prior (invoke #'enter-handler handling (result :car e)))
              (protected (lambda ()
                           (when name (store-name name (result :car e) target))
                           (statements hbody))
                         (lambda ()
                           (invoke #'leave-handler handling (result :car prior))
                           (when name
                             (if (eq (name-kind *scope* name) :global)
                                 (invoke #'clear-global (literal (global-cell name)))
                                 (store-name name (constant :unbound) target)))))
              (emit :jump done)
              (emit :label next))))
        ;; No clause matched.
        (invoke #'signal-exception (result :car e)))
      (emit :label done))))

(defun inline-with (node item body)
  (declare (ignore node))
  (let ((manager (hidden-cell)))
    (emit :cell-store manager (invoke #'context-open (expression (car item))))
    (let ((value (invoke #'context-enter (result :car manager))))
      (protected (lambda ()
                   (when (cdr item) (assign (cdr item) value))
                   (statements body))
                 (lambda () (invoke #'context-close (result :car manager)))
                 (lambda (e)
                   (let ((suppressed (label)))
                     (emit :branch-eq (invoke #'context-fail (result :car manager) e) (constant :t) suppressed)
                     (invoke #'signal-exception e)
                     (emit :label suppressed)))))))

(defun store-handler (k)
  (setf (frame-handler *frame*) k)
  (emit :cell-store (variable-home ".handler" nil) (literal k)))

(defun exit-through (record kind)
  (pushnew kind (exit-record-uses record))
  (emit :cell-store (exit-record-why record) (literal kind))
  (emit :jump (exit-record-label record)))

(defun protected (body cleanup &optional on-exception)
  ;; Run BODY, then CLEANUP however BODY is left. ON-EXCEPTION, given the
  ;; exception, replaces the cleanup when BODY raises.
  (let* ((outer (frame-handler *frame*)) (outer-exits (frame-exits *frame*))
         (record (make-exit-record :why (hidden-cell) :value (hidden-cell) :label (label)
                                   :handler outer :exits outer-exits))
         (done (label)))
    (multiple-value-bind (k entry) (entry-point)
      (store-handler k)
      (push record (frame-exits *frame*))
      (funcall body)
      (setf (frame-exits *frame*) outer-exits)
      (emit :cell-store (exit-record-why record) (constant :normal))
      (emit :jump (exit-record-label record))
      ;; The exception arrives through GUARDED-STEP.
      (emit :label entry)
      (store-handler outer)
      (let ((e (result :car (variable-home ".exception" nil))))
        (if on-exception
            (progn (funcall on-exception e) (emit :jump done))
            (progn (emit :cell-store (exit-record-value record) e)
                   (emit :cell-store (exit-record-why record) (literal :raise))
                   (emit :jump (exit-record-label record)))))
      (emit :label (exit-record-label record))
      (store-handler outer)
      (funcall cleanup)
      ;; Repeat the exit that brought us here, or reraise.
      (let ((why (result :car (exit-record-why record)))
            (targets (loop for kind in (exit-record-uses record) collect (cons kind (label)))))
        (emit :branch-eq why (constant :normal) done)
        (loop for (kind . l) in targets do (emit :branch-eq why (literal kind) l))
        (invoke #'signal-exception (result :car (exit-record-value record)))
        (loop for (kind . l) in targets do
          (emit :label l)
          (cond ((eq kind :return) (function-return (result :car (exit-record-value record))))
                ((eq kind +break+) (compile-break nil))
                (t (compile-continue nil)))))
      (emit :label done))))

;;; Classes

(defun class-definition (node)
  (destructuring-bind (name bases body decorators) (cddr node)
    (let* ((decorator-homes (mapcar #'expression decorators))
           (base-homes (operands (mapcar (lambda (a) (car (last a))) bases)))
           (spec (mapcar (lambda (a) (if (eq (car a) :keyword) (second a) (car a))) bases))
           (scope (node-scope node))
           (qualname (qualify-name name))
           ;; A class belongs to the module its globals name now: a
           ;; module may rename itself, as _collections_abc does.
           (namespace (apply #'invoke #'prepare-namespace (literal qualname)
                             (invoke #'current-module-name (literal *globals*) (literal *module-name*))
                             (literal name) (literal spec) base-homes))
           (code (let ((*scope* scope) (*qualname* qualname) (*parameters* nil)
                       (*core-name* (intern qualname :keyword)))
                   (closure 1 (lambda ()
                                (with-function-frame (:class)
                                  (bind-local ".ns" 0)
                                  (let ((cell (result :cons (constant :unbound) (literal nil))))
                                    (bind-local "__class__" cell)
                                    (when (docstring body)
                                      (invoke #'class-store 0 (literal "__doc__") (literal (docstring body))))
                                    (statements body)
                                    cell))))))
           (cell (invoke #'call1 code namespace))
           (class (apply #'invoke #'build-class (literal name) namespace cell (literal spec) base-homes)))
      (dolist (d (reverse decorator-homes))
        (setf class (invoke #'call1 d class)))
      (store-name name class node))))

(defun make-namespace (qualname module)
  (let ((ns (make-hash-table :test 'equal)))
    (class-store ns "__module__" module)
    (class-store ns "__qualname__" qualname)
    ns))
