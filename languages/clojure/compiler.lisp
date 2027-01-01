;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defvar *namespace*)
(defvar *vars*)
(defvar *macros*)
(defvar *pending-definitions* nil)
(defvar *boxed-specials* nil)

(defun find-var-cell (name)
  (or (car (find name *pending-definitions* :test #'equal
                 :key (lambda (entry) (second (car entry)))))
      (gethash name *vars*)))

(defun compile-form (build)
  ;; Recursive references need the proposed cells while building Core.
  ;; Publish only once the entire form compiles, before its initializer
  ;; runs. An initializer that throws still leaves the new metadata.
  (let* ((*pending-definitions* nil)
         (*boxed-specials* nil)
         ;; Let a hot loop enter T2 in the middle of a call. A loop that
         ;; is entered once never becomes hot by its entry count.
         (egcl.xc::*helper-osr* (eq *tier* :auto))
         (compiled (compile-body 0 build)))
    (loop for (cell . metadata) in (nreverse *pending-definitions*) do
      (setf (gethash (second cell) *vars*) cell
            (cddr cell) (list metadata)))
    compiled))

(defun fail (node message &rest args)
  (error "~A: ~A" (form-location node) (apply #'format nil message args)))

(defun name-p (value)
  (and (symbolp value)
       (if (symbol-package value)
           (eq (symbol-package value) (find-package :evergreen.clojure.names))
           (not (keyword-value-p value)))))

(defun identifier (node)
  (unless (and node (name-p (form-value node))) (error "expected an identifier"))
  (form-value node))

(defun bindings (node)
  (unless (and node (vector-form-p (form-value node))) (error "expected a binding vector"))
  (vector-form-items (form-value node)))

(defun qualify (name)
  (if (and (find #\/ name) (> (length name) 1)) name
      (concatenate 'string *namespace* "/" name)))

(defun var-cell (node)
  (let ((name (symbol-name (identifier node))))
    (or (find-var-cell (resolve-name name))
        (find-var-cell (concatenate 'string "clojure.core/" name))
        (protocol-interface-cell name)
        (unbound-name node name))))

(defun body-forms (forms target)
  (if forms
      (loop for (node . more) on forms
            for dst = (expression node (unless more target))
            finally (return dst))
      (literal nil)))

(defun literal-map-p (node)
  (and node (map-form-p (form-value node)) (not (map-form-set-p (form-value node)))))

(defun check-conditions (checks)
  (when (and checks (assertions-enabled-p))
    (dolist (check checks)
      (result :invoke (literal #'check-assertion) (expression check)
              (literal (form-location check))))))

(defun loop-body (forms slots &optional patterns conditions)
  (let ((header (gensym)))
    (emit :label header)
    (emit :poll)
    ;; Recompute the local names from the current iteration's slots.
    (loop for pattern in patterns for slot in slots do (bind-pattern pattern slot))
    (let ((pre nil) (post nil))
      (when conditions
        (loop for (key value) on (map-form-items (form-value conditions)) by #'cddr do
          (cond ((eq (form-value key) (keyword-name "pre")) (setf pre (bindings value)))
                ((eq (form-value key) (keyword-name "post")) (setf post (bindings value))))))
      (check-conditions pre)
      ;; With a postcondition the body no longer ends in tail position.
      (let ((answer (body-forms forms (unless post (cons header slots)))))
        (when post
          (push (cons (clojure-name "%") answer) (builder-locals *body*))
          (check-conditions post))
        answer))))

(defun recur-form (node args target)
  (unless target (fail node "recur must be in tail position inside loop or fn"))
  (unless (= (length args) (length (cdr target))) (fail node "wrong recur arity"))
  ;; Snapshot every argument before assigning any iteration slot. An
  ;; operand may refer directly to a slot another operand will replace.
  (let ((values (loop for arg in args collect (result :copy (expression arg)))))
    (loop for dst in (cdr target) for value in values do (emit :copy dst value))
    (emit :jump (car target))
    (literal nil)))

(defvar *double-bindings* nil)
(defvar *method-argument-types* nil)

(defun primitive-double-p (node)
  ;; A boxed Double and a primitive double have the same representation
  ;; here. Keep the distinction for array stores and int casts. Track the binding
  ;; itself so a shadowing parameter never inherits its type.
  (let ((x (form-value node)))
    (or (typep x 'double-float)
        (and (name-p x) (member (assoc x (builder-locals *body*)) *double-bindings*))
        (and (consp x) (not (assoc (form-value (first x)) (builder-locals *body*)))
             (let ((op (operator-name x)))
               (or (equal op "double")
                   (and (member op '("+" "-" "*" "/") :test #'equal)
                        (some #'primitive-double-p (rest x)))))))))

(defun let-form (node args target loop-p)
  (let ((pairs (bindings (first args)))
        (*double-bindings* *double-bindings*)
        (*method-argument-types* *method-argument-types*)
        (outer (builder-locals *body*)) (slots nil))
    (unless (evenp (length pairs)) (fail node "incomplete binding pair"))
    (loop for (name value) on pairs by #'cddr do
      (let ((dst (expression value)))
        (when loop-p
          (setf dst (result :copy dst))
          (push dst slots))
        (let* ((simple (and (not loop-p) (name-p (form-value name))))
               (double (and simple (primitive-double-p value)))
               (kind (and simple (method-argument-type value))))
          (bind-pattern name dst)
          (when (member kind '(:long :double))
            (push (cons (first (builder-locals *body*)) kind) *method-argument-types*))
          (when double (push (first (builder-locals *body*)) *double-bindings*)))))
    (prog1 (if loop-p (loop-body (rest args) (nreverse slots)
                                (loop for (name) on pairs by #'cddr collect name))
               (body-forms (rest args) target))
      (setf (builder-locals *body*) outer))))

(defun no-function-body (count)
  (error "no function body accepts ~D arguments" count))

(defun rest-sequence (tail)
  (when tail (persistent-list tail)))

(defun function-dispatch (fixed variadic named bodies)
  ;; Each branch is an ordinary Core closure, and so is the function
  ;; that chooses one by the number of arguments it was given. A named
  ;; function passes itself first so recur still has exactly the source
  ;; slots. It finds itself in a cell filled once the closure exists.
  (let* ((outer (builder-locals *body*))
         (keys (loop for body in bodies for key = (list nil)
                     do (push (cons key body) (builder-locals *body*))
                     collect key))
         (cell (when named (list nil)))
         (positional (if variadic (car variadic) (reduce #'max fixed :key #'car))))
    (when cell
      (push (cons cell (result :cons (literal nil) (literal nil))) (builder-locals *body*)))
    (let ((fn (closure 0
                (lambda ()
                  (let ((count *argument-count*) (rest *rest-arguments*)
                        (arms (loop for entry in fixed collect (cons (gensym) entry)))
                        (missing (gensym)))
                    (flet ((call (index arguments)
                             (apply #'tail-invoke (lexical-home (nth index keys))
                                    (append (when cell (list (result :car (lexical-home cell))))
                                            arguments))))
                      ;; An exact fixed arity wins. Below the variadic
                      ;; minimum every other count is an error.
                      (loop for (label arity) in arms do
                        (emit :branch-eq count (literal arity) label))
                      (if variadic
                          (dotimes (arity positional)
                            (unless (assoc arity fixed)
                              (emit :branch-eq count (literal arity) missing)))
                          (emit :jump missing))
                      (when variadic
                        (call (cdr variadic)
                              (append (loop for i below positional collect i)
                                      (list (result :invoke (literal #'rest-sequence) rest)))))
                      (loop for (label arity . index) in arms do
                        (emit :label label)
                        (call index (loop for i below arity collect i)))
                      (emit :label missing)
                      (result :invoke (literal #'no-function-body) count))))
                :optional positional :rest t)))
      (when cell (emit :cell-store (cdr (assoc cell (builder-locals *body*))) fn))
      (setf (builder-locals *body*) outer)
      (if variadic
          (result :invoke (literal #'register-variadic) fn (literal (car variadic))
                  (literal (and named t)) (nth (cdr variadic) bodies))
          fn))))

(defvar *mutable-fields* nil)

(defun mutable-field (name)
  ;; Match the binding, so an argument or a let can shadow a field.
  (let ((binding (assoc name (builder-locals *body*))))
    (when (member binding *mutable-fields*) (cdr binding))))

(defun field-closure (arity build &optional arguments)
  ;; A nested function captures the current value, never the private
  ;; mutable cell. Only read fields that the closure actually captures.
  (multiple-value-bind (fn captures)
      (let ((*mutable-fields* nil)) (compile-body arity build :arguments arguments))
    (dolist (capture captures)
      (when (find (car capture) *mutable-fields* :key #'cdr)
        (setf (car capture) (result :invoke (literal #'volatile-read) (car capture)))))
    (close-body fn captures)))

(defun fn-branch (self params body group)
  (let ((start (if self 1 0)))
    (field-closure (+ start (length params))
      (lambda ()
        ;; By the time a branch runs all its siblings are installed.
        ;; Read the closures themselves so identity and variadic apply work.
        (loop for (name . cell) in group unless (eq name self) do
          (push (cons name (result :car (lexical-home cell))) (builder-locals *body*)))
        (when self (push (cons self 0) (builder-locals *body*)))
        ;; A lone map is the return value, even if it contains :pre.
        (let ((conditions (when (and (cdr body) (literal-map-p (car body))) (pop body))))
          (loop-body body (loop repeat (length params) for i from start collect i)
                     params conditions)))
      ;; A destructured parameter has no single name to show.
      (when *debugging*
        (append (when self (list (symbol-name self)))
                (loop for param in params for value = (form-value param)
                      collect (if (name-p value) (symbol-name value) "argument")))))))

(defvar *definition-name* nil)

(defun fn-form (node args &optional group)
  (let* ((*boxed-specials* nil)
         (self (when (and args (name-p (form-value (car args)))) (identifier (pop args))))
         ;; A defn names its function. Functions nested in it do not
         ;; inherit the name.
         (*core-name* (body-name (cond (*definition-name*)
                                       (self (symbol-name self))
                                       (t "fn"))
                                 (form-location node)))
         (*definition-name* nil)
         (branches (if (and args (vector-form-p (form-value (first args))))
                       (list args)
                       (loop for clause in args for forms = (form-value clause)
                             do (unless (consp forms) (fail clause "invalid function body"))
                             collect forms)))
         (fixed nil) (variadic nil) (bodies nil))
    (unless branches (fail node "missing function body"))
    (loop for (header . body) in branches for index from 0
          for params = (bindings header)
          for amp = (position (intern "&" :evergreen.clojure.names) params :key #'form-value)
          do (if amp
                 (progn
                   (when variadic (fail header "multiple variadic bodies"))
                   (unless (and (= (length params) (+ amp 2))
                                (not (eq (form-value (nth (1+ amp) params))
                                         (form-value (nth amp params)))))
                     (fail header "expected one binding after &"))
                   (setf variadic (cons amp index)
                         params (append (subseq params 0 amp) (nthcdr (1+ amp) params))))
                 (progn
                   (when (assoc (length params) fixed) (fail header "duplicate function arity"))
                   (push (cons (length params) index) fixed)))
             (push (fn-branch self params body group) bodies))
    (when (and variadic (some (lambda (entry) (> (car entry) (car variadic))) fixed))
      (fail node "fixed arity exceeds variadic minimum"))
    (if (or self variadic (cdr bodies))
        (function-dispatch fixed variadic self (nreverse bodies))
        (car bodies))))

(defun letfn-form (node args target)
  (let ((pairs (bindings (first args))) (outer (builder-locals *body*)) (group nil))
    (unless (evenp (length pairs)) (fail node "incomplete letfn binding"))
    ;; Allocate a fresh set of cells at each evaluation. A closure can
    ;; capture a later sibling before that sibling has been constructed.
    (loop for (key) on pairs by #'cddr for name = (identifier key) for cell = (list name) do
      (when (assoc name group) (fail key "duplicate letfn binding"))
      (push (cons name cell) group)
      (push (cons cell (result :cons (literal nil) (literal nil))) (builder-locals *body*)))
    (setf group (nreverse group))
    (loop for (nil value) on pairs by #'cddr for (name . cell) in group
          for form = (form-value value) do
      (unless (member (operator-name form) '("fn" "fn*") :test #'equal)
        (fail value "expected a function in letfn"))
      (let ((fn (fn-form value (rest form) group)))
        (emit :cell-store (lexical-home cell) fn)
        (push (cons name fn) (builder-locals *body*))))
    (prog1 (body-forms (rest args) target)
      (setf (builder-locals *body*) outer))))

(defun defn-declaration (node signature metadata)
  (flet ((attributes (entry)
           (each-entry (quoted-data entry)
                       (lambda (k v) (setf metadata (put metadata k v))))))
    (when (and signature (stringp (form-value (first signature))))
      (setf metadata (put metadata (keyword-name "doc") (form-value (pop signature)))))
    (when (literal-map-p (first signature)) (attributes (pop signature)))
    (unless signature (fail node "missing function body"))
    (let ((single (vector-form-p (form-value (first signature)))))
      (when (and (not single) (literal-map-p (car (last signature))))
        (attributes (car (last signature)))
        (setf signature (butlast signature)))
      (let ((params (if single (list (car signature))
                        (loop for clause in signature for parts = (form-value clause)
                              unless (consp parts) do (fail clause "invalid function body")
                              collect (first parts)))))
        (values signature (put metadata (keyword-name "arglists")
                               (persistent-list (mapcar #'quoted-data params))))))))

(defun install-var-metadata (cell attributes)
  (setf (third cell) attributes))

(defun compile-var-metadata (node cell metadata kind)
  ;; A defn's generated argument lists describe the source parameters.
  ;; User expressions, including :test functions, capture lexical locals.
  (when metadata
    (let ((out nil))
      (each-entry metadata
        (lambda (key value)
          (when (and (not (and kind (eq key (keyword-name "arglists"))))
                     (or (name-p value) (seq-p value) (pmap-p value) (pvec-p value)))
            (setf out (result :invoke (literal #'put) (or out (literal metadata))
                              (literal key) (expression (source-form value (form-location node))))))))
      (when out
        (result :invoke (literal #'install-var-metadata) (literal cell) out)))))

(defun def-form (node args kind)
  (let* ((name (qualify (symbol-name (identifier (first args)))))
         (cell (or (find-var-cell name) (list (unbound-root name) name)))
         (metadata (form-metadata (first args)))
         (body (rest args)))
    (unless (or kind (<= 1 (length args) 2)) (fail node "expected a name and optional value"))
    (when kind
      (multiple-value-setq (body metadata) (defn-declaration node body metadata)))
    (when (eq kind :macro)
      ;; Record the public argument lists before adding the hidden arguments.
      (setf metadata (put metadata (keyword-name "macro") :true)
            body (macro-parameters node body)))
    (push (cons cell metadata) *pending-definitions*)
    (compile-var-metadata node cell metadata kind)
    (when body
      (let ((dst (if kind
                     (let ((*definition-name* name)) (fn-form node body))
                     (expression (first body)))))
        (result :invoke (literal #'update-root) (literal cell) dst)))
    (literal cell)))

(defun if-form (node args target)
  (unless (<= 2 (length args) 3) (fail node "expected two or three operands"))
  (let ((dst (home)) (test (expression (first args))) (no (gensym)) (done (gensym)))
    (emit :branch-nil test no)
    (emit :branch-eq test (literal :false) no)
    (emit :copy dst (expression (second args) target))
    (emit :jump done)
    (emit :label no)
    (emit :copy dst (if (third args) (expression (third args) target) (literal nil)))
    (emit :label done)
    dst))

(defun case-index (table value)
  (unless (eq (float-special value) :nan) (lookup table value)))

(defun integer-case-index (table value)
  ;; A type mismatch in an integer switch must not hash a lazy input.
  (when (or (integerp value) (big-int-p value) (small-int-p value))
    (lookup table value)))

(defun case-dispatcher (table)
  (each-entry table
              (lambda (key index)
                (declare (ignore index))
                (unless (and (or (integerp key) (big-int-p key) (small-int-p key))
                             (typep (exact-value key) '(signed-byte 32)))
                  (return-from case-dispatcher #'case-index))))
  #'integer-case-index)

(defun case-form (node args target)
  (unless (<= 3 (length args) 4) (fail node "invalid case* operands"))
  (let* ((value (expression (first args)))
         (table (quoted-data (second args)))
         (index (result :invoke (literal (case-dispatcher table)) (literal table) value))
         (branches (bindings (third args)))
         (labels (loop repeat (length branches) collect (gensym)))
         (dst (home)) (done (gensym)))
    ;; Dispatch on small integers after one hash lookup. Keep all arms
    ;; inside the enclosing function so a tail recur keeps its target.
    (loop for label in labels for i from 0 do (emit :branch-eq index (literal i) label))
    (emit :copy dst (if (fourth args) (expression (fourth args) target)
                        (result :invoke (literal #'no-matching-clause) value)))
    (emit :jump done)
    (loop for label in labels for branch in branches do
      (emit :label label)
      (emit :copy dst (expression branch target))
      (emit :jump done))
    (emit :label done)
    dst))

(defun inline-binary-p (op args)
  ;; Keep large tables of constant expressions compact. A normal call
  ;; still observes shadowing and redefinition. The inline equality
  ;; path cannot succeed if a literal operand is not a fixnum.
  (let ((values (mapcar #'form-value args)))
    (not (or (every #'numeric-value-p values)
             (and (equal op "=")
                  (some (lambda (x) (and (numeric-value-p x) (not (typep x 'fixnum)))) values))))))

(defun builtin-binary (op homes location &optional constants)
  ;; The operator was read before its operands, as for any call. While
  ;; it is still the function clojure.core starts with, fixnums and
  ;; doubles stay in line. A redefined or shadowed name takes the
  ;; ordinary call.
  ;; CONSTANTS holds, for each operand, the fixnum it is a literal of.
  (destructuring-bind (fn x y) homes
    (labels ((numeric (builtin fast &optional (integers fast))
               ;; Direct operations only accept host numbers. Preserve
               ;; the inline paths for word integers and doubles. Route
               ;; tagged values and mixed types to the Clojure function.
               ;; INTEGERS emits the operation for two fixnums and FAST
               ;; for two doubles.
               (guarded-binding fn builtin
                 (lambda ()
                   (let ((truth (literal t)) (other (gensym)) (fallback (gensym))
                         (end (gensym)) (dst (home))
                         ;; A product can overflow a signed long even if
                         ;; both operands are fixnums.
                         (low (if (equal op "*") -2147483648 most-negative-fixnum))
                         (high (if (equal op "*") 2147483647 most-positive-fixnum)))
                     (loop for v in (list x y) for constant in (or constants '(nil nil)) do
                       ;; A literal in range needs no test when it runs.
                       (unless (and constant (<= low constant high))
                         (emit :branch-nil (result :fixnum-test v truth low high) other)))
                     (emit :copy dst (funcall integers))
                     (emit :jump end)
                     (emit :label other)
                     (dolist (v (list x y))
                       (emit :branch-nil (result :tag-test v truth :double-float) fallback))
                     (emit :copy dst (funcall fast))
                     (emit :jump end)
                     (emit :label fallback)
                     (let ((checked (lambda (a b)
                                      (unless (and (numeric-value-p a) (numeric-value-p b))
                                        (invalid a b))
                                      (funcall builtin a b))))
                       (emit :copy dst (result :invoke (literal checked) x y)))
                     (emit :label end)
                     dst))
                 (lambda () (emit-call homes))))
             (invalid (a b)
               (declare (ignore a b))
               (error "~A: ~A requires numeric operands" location op))
             (arithmetic (kind builtin)
               (numeric builtin (lambda () (result kind x y (failure-slot #'invalid))))))
      (cond ((member op '("<" ">" "<=" ">=") :test #'equal)
             (let ((builtin (symbol-function
                             (cdr (assoc op '(("<" . less-than) (">" . greater-than)
                                              ("<=" . at-most) (">=" . at-least))
                                         :test #'equal)))))
               (if (eq egcl.abi::*machine-target* :x64)
                   ;; Two fixnums compare as words. Two doubles take the
                   ;; comparison that orders any two reals.
                   (numeric builtin
                            (lambda () (ordered-test op x y #'invalid (literal :true) (literal :false)))
                            (lambda () (fixnum-comparison op x y :true :false)))
                   (emit-call homes))))
            ((equal op "+") (arithmetic :add #'add-numbers))
            ((equal op "-") (arithmetic :sub #'subtract-numbers))
            ((equal op "*") (arithmetic :rational-product #'multiply-numbers))
            (t
             (guarded-binding fn #'equal-values
               (lambda ()
                 ;; Two fixnums are equal exactly when they are identical.
                 (guarded-fixnum-operation x y
                   (lambda ()
                     (let ((same (gensym)) (done (gensym)) (dst (home)))
                       (emit :branch-eq x y same)
                       (emit :copy dst (literal :false))
                       (emit :jump done)
                       (emit :label same)
                       (emit :copy dst (literal :true))
                       (emit :label done)
                       dst))
                   (lambda () (result :invoke (literal #'equal-values) x y))))
               (lambda () (emit-call homes))))))))

(defun builtin-step (op homes)
  ;; While inc or dec is still the function clojure.core starts with, a
  ;; fixnum operand is stepped in line, as (+ x 1) is. Any other operand,
  ;; and a redefined or shadowed name, takes the ordinary call.
  (destructuring-bind (fn x) homes
    (let ((builtin (if (equal op "inc") #'increment #'decrement)))
      (guarded-binding fn builtin
        (lambda ()
          (let ((other (gensym)) (done (gensym)) (dst (home)))
            (emit :branch-nil (result :fixnum-test x (literal t) most-negative-fixnum
                                      most-positive-fixnum)
                  other)
            (emit :copy dst (result (if (equal op "inc") :add :sub) x (literal 1)
                                    (failure-slot (lambda (a b)
                                                    (declare (ignore a b))
                                                    (error "~A requires a number" op)))))
            (emit :jump done)
            (emit :label other)
            (emit :copy dst (result :invoke (literal builtin) x))
            (emit :label done)
            dst))
        (lambda () (emit-call homes))))))

(defun constant-item-p (node)
  (let ((x (form-value node)))
    (cond ((vector-form-p x) (every #'constant-item-p (vector-form-items x)))
          ((map-form-p x) (every #'constant-item-p (map-form-items x)))
          (t (and (atom x) (not (name-p x)))))))

(defun collection-emitter (items)
  ;; Constant collections are loaded as data, with independent boxes for
  ;; their numeric elements. Computed elements use ordinary expressions.
  (if (and (some (lambda (item) (float-special (form-value item))) items)
           (every #'constant-item-p items))
      (lambda (item) (let ((*boxed-specials* nil)) (expression item)))
      #'expression))

(defun boxed-special (value)
  ;; Symbolic numbers share a box within one compiled function. Preserve
  ;; the distinction between a literal and a separately computed NaN.
  (let ((bits (egcl-prim:double-high value)))
    (or (cdr (assoc bits *boxed-specials*))
        (let ((box (box-float value)))
          (push (cons bits box) *boxed-specials*)
          box))))

(defun vector-expression (items)
  ;; A literal can have more items than the native call argument limit.
  ;; Fill a vector one leaf at a time, carrying the previous result
  ;; forward and evaluating each source expression once, left to right.
  (if (<= (length items) 32)
      (apply #'result :invoke (literal #'make-vec) (mapcar (collection-emitter items) items))
      (let ((out (literal (make-vec))) (append-items (literal #'extend-vector))
            (emit-item (collection-emitter items)))
        (loop while items do
          (setf out (apply #'result :invoke append-items out
                           (loop repeat 32 while items collect (funcall emit-item (pop items))))))
        out)))

(defun expression (node &optional target)
  (let* ((node (expand-use node)) (value (form-value node))
         (*source-position* (or (and *debugging* (form-location node)) *source-position*)))
    (cond ((and (form-metadata node)
                (or (map-form-p value) (vector-form-p value) (eq value :empty)
                    (member (operator-name value) '("fn" "fn*" "reify") :test #'equal)))
           ;; Metadata on a literal or function is evaluated in the same
           ;; lexical scope. Quoted collections keep their metadata as data.
           (let ((where (form-location node)))
             (result :invoke (literal #'with-meta) (expression (form value where))
                     (expression (source-form (form-metadata node) where)))))
          ((name-p value)
           (let ((field (mutable-field value)))
             (cond (field (result :invoke (literal #'volatile-read) field))
                   ((primitive-double-p node)
                    (result :invoke (literal #'box-float) (lexical-home value)))
                   (t (or (lexical-home value) (read-var node))))))
          ((map-form-p value)
           (apply #'result :invoke
                  (literal (if (map-form-set-p value) #'set-literal #'map-literal))
                  (mapcar (collection-emitter (map-form-items value)) (map-form-items value))))
          ((var-literal-p value) (literal (var-literal-cell value)))
          ((vector-form-p value) (vector-expression (vector-form-items value)))
          ((and (typep value 'double-float) (float-special value))
           (literal (boxed-special value)))
          ((atom value) (literal value))
          (t
           (let ((args (cdr value)) (op (operator-name value)))
             (cond ((equal op "quote")
                    (unless (= (length args) 1) (fail node "quote takes one argument"))
                    (literal (quoted-data (first args))))
                   ;; The portable delay macro expands to this constructor.
                   ((and (equal op "new") (= 2 (length args))
                         (eq (form-value (first args)) (clojure-name "clojure.lang.Delay")))
                    (result :invoke (literal #'make-delay) (expression (second args))))
                   ((and (equal op "new") args (name-p (form-value (first args))))
                    (let* ((name (symbol-name (identifier (first args))))
                           (class (or (find-var-cell (resolve-name name))
                                      (find-var-cell (concatenate 'string "clojure.core/" name))))
                           (ctor (and class (find-var-cell (concatenate 'string (second class) ".")))))
                      (unless (and (native-class-p (car class)) ctor) (unavailable-host node))
                      (apply #'result :invoke (literal (car ctor)) (mapcar #'expression (cdr args)))))
                   ((and op (eql 0 (search ".-" op)) (> (length op) 2))
                    (unless (= (length args) 1) (fail node "field access requires one target"))
                    (result :invoke (literal #'public-field) (expression (car args))
                            (literal (keyword-name (subseq op 2)))))
                   ((equal op "set!")
                    (unless (= (length args) 2) (fail node "set! requires a target and value"))
                    (let* ((name (identifier (first args))) (field (mutable-field name)))
                      (cond (field (result :invoke (literal #'volatile-reset) field
                                           (expression (second args))))
                            ((lexical-home name) (fail node "cannot assign an immutable local"))
                            (t (let ((cell (var-cell (first args))))
                                 (check-visibility node cell)
                                 (result :invoke (literal #'set-var-value) (literal cell)
                                         (expression (second args))))))))
                   ((equal op "evergreen/assertion-failed")
                    (unless (= 1 (length args)) (fail node "expected one assertion message"))
                    (result :invoke (literal #'assertion-failed) (literal (form-location node))
                            (expression (first args))))
                   ;; Date's zero-argument accessor is the same operation
                   ;; as inst-ms on a native instant.
                   ((or (and (equal op ".getTime") (= 1 (length args)))
                        (and (equal op ".") (= 2 (length args))
                             (eq (form-value (second args)) (clojure-name "getTime"))))
                    (result :invoke (literal #'instant-milliseconds) (expression (first args))))
                   ((and (equal op ".") (second args) (name-p (form-value (second args))))
                    (compile-dot node (symbol-name (identifier (second args))) (car args) (cddr args)))
                   ((and (equal op ".") (= (length args) 2) (consp (form-value (second args))))
                    (let ((call (form-value (second args))))
                      (compile-dot node (symbol-name (identifier (car call))) (car args) (cdr call))))
                   ((and op (> (length op) 1) (char= (char op 0) #\.) (char/= (char op 1) #\.))
                    (compile-dot node (subseq op 1) (car args) (cdr args)))
                   ((member op '("import" "new" "." "..") :test #'equal)
                    (unavailable-host node))
                   ((equal op "var") (compile-var node args))
                   ((equal op "binding") (compile-binding node args))
                   ((equal op "reify") (compile-reify args))
                   ((equal op "proxy") (compile-proxy node args))
                   ((equal op "defrecord") (install-type node args t :nested t))
                   ((equal op "deftype") (install-type node args nil :nested t))
                   ((equal op "extend-type")
                    (extend-groups (class-at (first args)) (rest args) nil :runtime t))
                   ((equal op "extend-protocol")
                    (extend-groups (protocol-at (first args)) (rest args) t :runtime t))
                   ((equal op "try") (compile-try args))
                   ((equal op "throw") (compile-throw node args))
                   ((equal op "if") (if-form node args target))
                   ((equal op "case*") (case-form node args target))
                   ((equal op "do") (body-forms args target))
                   ((equal op "letfn*") (letfn-form node args target))
                   ((equal op "let") (let-form node args target nil))
                   ((equal op "loop") (let-form node args nil t))
                   ((equal op "recur") (recur-form node args target))
                   ((equal op "dosync")
                    (result :invoke (literal #'dosync)
                            (field-closure 0 (lambda () (body-forms args nil)))))
                   ((equal op "future")
                    (result :invoke (literal #'submit-future)
                            (field-closure 0 (lambda () (loop-body args nil)))))
                   ((equal op "lazy-seq")
                    (result :invoke (literal #'deferred)
                            (field-closure 0 (lambda () (loop-body args nil)))))
                   ((member op '("fn" "fn*") :test #'equal) (fn-form node args))
                   ((equal op "def") (def-form node args nil))
                   ((equal op "defn") (def-form node args :function))
                   ((and (equal op "=") (= (length args) 2) (some #'primitive-double-p args))
                    (let ((homes (mapcar #'expression value)))
                      (guarded-binding (car homes) #'equal-values
                        (lambda () (apply #'result :invoke (literal #'direct-double-equal) (cdr homes)))
                        (lambda () (emit-call homes)))))
                   ((and (equal op "int") (= (length args) 1) (primitive-double-p (first args)))
                    (let ((homes (mapcar #'expression value)))
                      (guarded-binding (car homes) #'boxed-int
                        (lambda () (result :invoke (literal #'direct-int) (second homes)))
                        (lambda () (emit-call homes)))))
                   ((and (equal op "aset") (= (length args) 3) (primitive-double-p (third args)))
                    (let ((homes (mapcar #'expression value)))
                      (guarded-binding (car homes) #'array-set
                        (lambda () (apply #'result :invoke (literal #'array-set-double) (cdr homes)))
                        (lambda () (emit-call homes)))))
                   ((and (member op '("inc" "dec") :test #'equal) (= (length args) 1)
                         (not (numeric-value-p (form-value (first args)))))
                    (builtin-step op (mapcar #'expression value)))
                   ((and (member op '("+" "-" "*" "=" "<" ">" "<=" ">=") :test #'equal)
                         (= (length args) 2)
                         (inline-binary-p op args))
                    (builtin-binary op (mapcar #'expression value) (form-location node)
                                    (loop for arg in args for literal = (form-value arg)
                                          collect (and (typep literal 'fixnum) literal))))
                   (t (emit-call (mapcar #'expression value)))))))))

(defun top-level (node)
  (let* ((*core-name* (body-name "top-level" (form-location node))) (node (expand-use node))
         (value (form-value node)) (op (operator-name value)))
    (cond ((equal op "ns") (enter-namespace node (cdr value)))
          ;; Keep source locations on literal specs. Computed arguments
          ;; go through ordinary function application, including in a body.
          ((and (equal op "require") (every #'quoted-require-spec-p (cdr value)))
           (install-require-specs (mapcar (lambda (x) (second (form-value x))) (cdr value))))
          ((equal op "defprotocol") (install-protocol node (cdr value)))
          ((equal op "definterface") (install-interface node (cdr value)))
          ((equal op "extend-type") (extend-groups (class-at (second value)) (cddr value) nil))
          ((equal op "extend-protocol") (extend-groups (protocol-at (second value)) (cddr value) t))
          ((equal op "defrecord") (install-type node (cdr value) t))
          ((equal op "deftype") (install-type node (cdr value) nil))
          ((equal op "defmacro") (install-macro node (cdr value)))
          ((equal op "do")
           (let ((last nil))
             (dolist (form (cdr value) last) (setf last (top-level form)))))
          (t
           (let ((result (funcall (compile-form (lambda () (expression node))))))
             (when (member op '("defn" "def") :test #'equal)
               (remhash (second result) *macros*))
             result)))))
