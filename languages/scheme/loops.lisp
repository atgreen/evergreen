;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; A named let expands to ((letrec ((f (lambda (...) body))) f) ...).
;; Recognize the expanded, hygienic bindings. Reject any body that can
;; retain an iteration, mutate a parameter or invoke a callback before exit.
(defun loop-primitive (items)
  (let ((head (syntax-value (first items))))
    (and (name-p head) (= (length items) 3)
         (standard-binary head (symbol-name head)))))

(defun loop-negation-p (form)
  (let ((head (syntax-value (first form))))
    (and (eq head (identifier "not")) (= 2 (length form)) (standard-procedure head))))

(defun loop-pair-op (form)
  (let* ((head (syntax-value (first form)))
         (op (and (name-p head)
                  (assoc (symbol-name head)
                         '(("cons" 3 :cons) ("null?" 2 :null) ("pair?" 2 :pair)
                           ("car" 2 :car) ("cdr" 2 :cdr)
                           ("caar" 2 :car :car) ("cadr" 2 :cdr :car)
                           ("cdar" 2 :car :cdr) ("cddr" 2 :cdr :cdr)
                           ("caddr" 2 :cdr :cdr :car) ("cdddr" 2 :cdr :cdr :cdr))
                         :test #'equal))))
    (and op (= (length form) (second op)) (standard-procedure head) (cddr op))))

(defun loop-vector-op (form)
  (let ((head (syntax-value (car form))))
    (when (and (name-p head) (standard-procedure head))
      (cond ((and (eq head (identifier "vector-ref")) (= 3 (length form))) :svref)
            ((and (eq head (identifier "vector-set!")) (= 4 (length form))) :svstore)
            ((and (eq head (identifier "vector-length")) (= 2 (length form))) :array-size)))))

(defun quoted-empty-p (form)
  (and (eq (syntax-value (first form)) (identifier "quote"))
       (= 2 (length form)) (null (syntax-value (second form)))))

(defun loop-tail-form (node)
  ;; Strip only effect-free wrappers. DO expands to BEGIN with a dummy
  ;; (if #f #f) before its results. Any commands must still execute.
  (let* ((form (syntax-value node))
         (head (and (consp form) (syntax-value (first form)))))
    (cond ((eq head (identifier "begin"))
           (let ((prefix (and (= 3 (length form)) (syntax-value (second form)))))
             (cond ((= 2 (length form)) (second form))
                   ((and (consp prefix) (= 3 (length prefix))
                         (eq (syntax-value (first prefix)) (identifier "if"))
                         (eq (syntax-value (second prefix)) +false+)
                         (eq (syntax-value (third prefix)) +false+))
                    (third form))
                   (t node))))
          ((and (eq head (identifier "cond")) (= 3 (length form)))
           (let ((yes (syntax-value (second form))) (no (syntax-value (third form))))
             (if (and (= 2 (length yes)) (= 2 (length no))
                      (not (eq (syntax-value (first yes)) (identifier "else")))
                      (eq (syntax-value (first no)) (identifier "else"))
                      (not (eq (syntax-value (second yes)) (identifier "=>"))))
                 (at node (list (at node (identifier "if")) (first yes) (second yes) (second no)))
                 node)))
          (t node))))

(defun loop-logic-p (head)
  (or (eq head (identifier "and")) (eq head (identifier "or"))))

(defun loop-let-p (head)
  ;; Expansion turns a multi-binding LET* into nested single bindings.
  (or (eq head (identifier "let")) (eq head (identifier "let*"))))

(defun loop-literal-p (form)
  (or (numberp form) (eq form +true+) (eq form +false+)))

(defun closed-loop-shape (body name params &optional outer)
  (let ((shape :leaf) (enclosing outer) (exits nil))
    (labels ((sequence-safe (args tail)
               (loop for rest on args
                     always (safe (car rest) (and tail (null (cdr rest))))))
             (bindings-safe (args)
               (let* ((pairs (syntax-value (first args))) (old outer))
                 (when (and (cdr args)
                            (every (lambda (pair) (safe (second (syntax-value pair)) nil)) pairs))
                   (dolist (pair pairs) (push (syntax-value (first (syntax-value pair))) outer))
                   (prog1 (sequence-safe (cdr args) t)
                     (setf outer old)))))
             (safe (node tail)
               (let ((form (syntax-value (if tail (loop-tail-form node) node))))
                 (cond ((loop-literal-p form) t)
                       ((name-p form) (or (member form params) (member form outer)))
                       ((consp form)
                        (let ((head (syntax-value (car form))) (args (cdr form)))
                          (cond ((eq head (identifier "if"))
                                 (and tail (<= 2 (length args) 3)
                                      (safe (first args) nil)
                                      (safe (second args) t)
                                      (or (null (third args)) (safe (third args) t))))
                                ((loop-logic-p head) (sequence-safe args tail))
                                ((loop-let-p head) (and tail (bindings-safe args)))
                                ((eq head (identifier "begin"))
                                 (and tail args (sequence-safe args t)))
                                ((eq head name)
                                 (unless (eq shape :nested)
                                   (setf shape (if tail :tail :nested)))
                                 (and (= (length args) (length params))
                                      (every (lambda (x) (safe x nil)) args)))
                                ((quoted-empty-p form) t)
                                ((or (direct-local-p head args)
                                     (loop-primitive form) (loop-negation-p form)
                                     (loop-pair-op form) (loop-vector-op form))
                                 (every (lambda (x) (safe x nil)) args))
                                ((and tail (member head enclosing)
                                      (< (length args) *argument-group-size*))
                                 (pushnew head exits)
                                 (every (lambda (x) (safe x nil)) args)))))))))
      ;; A transfer leaves this native frame. Pending recursive returns
      ;; need the ordinary Scheme continuation path in that case.
      (when (and (safe body t) (or (null exits) (eq shape :tail)))
        (values shape exits)))))

(defun loop-predicate (op x y)
  (let ((yes (gensym)) (done (gensym)) (dst (home)))
    (cond ((equal op "=") (emit :branch-eq x y yes))
          ((equal op "<") (emit :exit-lt x y yes))
          ((equal op ">") (emit :exit-lt y x yes))
          ((equal op "<=") (emit :exit-ge y x yes))
          ((equal op ">=") (emit :exit-ge x y yes)))
    (emit :copy dst (literal +false+))
    (emit :jump done)
    (emit :label yes)
    (emit :copy dst (literal +true+))
    (emit :label done)
    dst))

(defun loop-selector (form path input)
  ;; Common Lisp permits CAR and CDR on NIL. On a failed test invoke
  ;; the Scheme selector on the original input for its precise error.
  (let ((bad (gensym)) (done (gensym)) (dst (home)) (x input) (truth (literal t)))
    (dolist (step path)
      (emit :branch-nil (result :tag-test x truth :cons) bad)
      (setf x (result step x)))
    (emit :copy dst x)
    (emit :jump done)
    (emit :label bad)
    (emit :invoke dst (literal (standard-procedure (syntax-value (first form)))) input)
    (emit :label done)
    dst))

(defun pair-result (form path x)
  (case (first path)
    (:null (loop-predicate "=" x (literal nil)))
    (:pair (loop-predicate "=" (result :tag-test x (literal t) :cons) (literal t)))
    (otherwise (loop-selector form path x))))

(defun loop-numeric-result (node form x y)
  (let* ((op (symbol-name (syntax-value (first form))))
         (arithmetic (cond ((equal op "+") :add)
                           ((equal op "-") :sub)
                           ((equal op "*") :rational-product)
                           ((equal op "/") :rational-divide))))
    (labels ((general ()
               (numeric-result (loop-primitive form) x y (syntax-location node)))
             (small ()
               (if arithmetic (result arithmetic x y) (loop-predicate op x y)))
             (double ()
               (if arithmetic (result arithmetic x y)
                   (loop-predicate op (result :real-compare x y) (literal 0))))
             (other ()
               (guarded-double-operation x y (not arithmetic) #'double #'general)))
      ;; Exact division must still reject an exact zero divisor.
      (if (eq arithmetic :rational-divide) (other)
          (guarded-fixnum-operation x y #'small #'other)))))

(defvar *loop-observer* nil)

(defun record-loop (body fn)
  ;; Tracing must not retain transient programs.
  (when *loop-observer*
    ;; Direct T2 installation bypasses the runtime promotion counter.
    ;; Remember the emitter chosen when this procedure was built.
    (setf (gethash fn *loop-observer*) (cons (syntax-location body) *tier*))))

;; These primitives cannot expose a pending return to call/cc.
;; Keep a private stack of saved values and return labels.
;; A tail call still jumps straight to START, with no new frame.
(defun grow-recursion-stack (values)
  (replace (make-array (* 2 (length values)) :initial-element nil) values))

;; A bounded scalar loop needs a pure relational test and a parallel
;; update for every variable. Numbers of other types must retain their
;; exactness, so only double literals are admissible as invariants.
(defun double-loop-plan (name params body)
  (unless (and params (eq egcl.abi::*machine-target* :x64)
               (eq egcl.abi::*target-os* :linux))
    (return-from double-loop-plan nil))
  (let ((form (syntax-value body)) (sources (copy-list params)))
    (labels ((decline () (return-from double-loop-plan nil))
             (operand (node)
               (let ((v (syntax-value node)))
                 (or (position v sources)
                     (when (typep v 'double-float)
                       (prog1 (length sources) (setf sources (append sources (list v)))))
                     (decline))))
             (update (node)
               (let ((v (syntax-value node)))
                 (if (consp v)
                     (let ((op (and (loop-primitive v) (symbol-name (syntax-value (car v))))))
                       (list (cond ((equal op "+") :add) ((equal op "-") :sub)
                                   ((equal op "*") :rational-product)
                                   ((equal op "/") :rational-divide)
                                   (t (decline)))
                             (operand (second v)) (operand (third v))))
                     (list :copy (operand node)))))
             (self (branch)
               (and (consp branch) (eq name (syntax-value (car branch))))))
      (unless (and (consp form) (eq (syntax-value (car form)) (identifier "if"))
                   (= 4 (length form)))
        (decline))
      (let* ((test (syntax-value (second form)))
             (yes (syntax-value (third form))) (no (syntax-value (fourth form)))
             (repeat (if (self yes) yes no))
             (op (and (consp test) (loop-primitive test) (symbol-name (syntax-value (car test))))))
        (unless (and op (self repeat) (not (and (self yes) (self no)))) (decline))
        (let* ((entry (assoc op '(("<" :lt :ge) (">" :gt :le) ("=" :eq :ne)
                                  ("<=" :le :gt) (">=" :ge :lt)) :test #'equal))
               (condition (list (if (self yes) (third entry) (second entry))
                                (operand (second test)) (operand (third test))))
               (updates (mapcar #'update (cdr repeat))))
          ;; The encoder has eight low XMM registers. Keep the old values
          ;; until every update has finished, including permutations.
          (when (and entry (> (length sources) (length params))
                     (<= (+ (length sources) (length params)) 8))
            (list (list condition updates) (nthcdr (length params) sources))))))))

(defun emit-double-loop (plan slots start)
  ;; The raw register values are split into tagged 32-bit halves before
  ;; the next poll. A failed guard leaves every input slot untouched.
  (let ((fallback (gensym)) (flag (home))
        (words (loop repeat (* 2 (length slots)) collect (home))))
    (apply #'emit :double-loop (first plan) (cons flag words)
           (append (mapcar #'cdr slots) (mapcar #'literal (second plan))))
    (emit :branch-nil flag fallback)
    (emit :poll)
    (dolist (slot slots)
      (emit :words-double (cdr slot) (pop words) (pop words)))
    (emit :jump start)
    (emit :label fallback)))

(defun emit-loop (name params body nested exits)
  (let* ((start (gensym)) (resume (gensym)) (done (gensym))
         (answer (home)) (labels nil)
         (zero (and nested (literal 0))) (one (and nested (literal 1)))
         (limit (and nested (literal 64))) (top (and nested (result :copy zero)))
         (stack (and nested (result :vector-call :fill limit zero)))
         (slots (loop for param in params for i from 0
                      collect (cons param (result :copy i)))))
    (labels ((save (src)
               (let ((ready (gensym)))
                 (emit :exit-lt top limit ready)
                 (emit :invoke stack (literal #'grow-recursion-stack) stack)
                 (emit :add limit limit limit)
                 (emit :label ready))
               (result :svstore stack top src)
               (emit :add top top one))
             (restore (dst)
               (emit :sub top top one)
               (emit :svref dst stack top))
             (recur (items live tail)
               (let ((args nil) (back (gensym)))
                 ;; An inner call can overwrite every parameter. Even in
                 ;; a flat loop, forwarding a parameter can form a swap.
                 ;; Other computed values already have private homes.
                 (dolist (arg (cdr items))
                   (let ((v (value arg (append args live))))
                     (push (if (or nested (rassoc v slots)) (result :copy v) v) args)))
                 (unless tail
                   (dolist (slot slots) (save (cdr slot)))
                   (dolist (src live) (save src))
                   (save (literal (length labels)))
                   (push back labels))
                 (loop for slot in slots for arg in (reverse args)
                       do (emit :copy (cdr slot) arg))
                 (emit :jump start)
                 (unless tail
                   (emit :label back)
                   (dolist (dst (reverse live)) (restore dst))
                   (dolist (slot (reverse slots)) (restore (cdr slot)))
                   answer)))
             (logic (form live in-tail)
               ;; Keep the actual winning value, including the empty list
               ;; and numbers. Only Scheme #f short-circuits AND.
               (let* ((and-p (eq (syntax-value (first form)) (identifier "and")))
                      (dst (if in-tail answer (home)))
                      (end (if in-tail resume (gensym)))
                      (no (literal +false+))
                      (rest (cdr form)))
                 (loop while (cdr rest) do
                   (emit :copy dst (value (pop rest) live))
                   (if and-p
                       (emit :branch-eq dst no end)
                       (let ((more (gensym)))
                         (emit :branch-eq dst no more)
                         (emit :jump end)
                         (emit :label more))))
                 (cond ((null rest)
                        (emit :copy dst (if and-p (literal +true+) no))
                        (when in-tail (emit :jump end)))
                       (in-tail (tail (car rest)))
                       (t (emit :copy dst (value (car rest) live))))
                 (unless in-tail (emit :label end))
                 dst))
             (tail-sequence (forms)
               (loop for rest on forms
                     do (if (cdr rest) (value (car rest) nil) (tail (car rest)))))
             (bindings (args)
               ;; Expansion gave each binder a unique name. Keep the
               ;; parameters first for parallel moves on a recursive call.
               ;; The remaining homes survive nested calls via SAVE.
               (let ((old slots))
                 (dolist (pair (syntax-value (first args)))
                   (let* ((parts (syntax-value pair))
                          (v (result :copy (value (second parts) nil))))
                     (setf slots (append slots (list (cons (syntax-value (first parts)) v))))))
                 (tail-sequence (cdr args))
                 (setf slots old)))
             (operation (op nodes live &optional operands)
               ;; A nested call may overwrite every parameter. Keep the
               ;; preceding operands alive without redoing earlier stores.
               (let ((args operands))
                 (dolist (node nodes)
                   (let ((v (value node (append args live))))
                     (push (if nested (result :copy v) v) args)))
                 (let ((dst (apply #'result op (reverse args))))
                   (if (eq op :svstore) (literal +unspecified+) dst))))
             (value (node live)
               (let ((form (syntax-value node)))
                 (cond ((loop-literal-p form) (literal form))
                       ((name-p form)
                        (or (cdr (assoc form slots))
                            ;; Capture the cell. An initializer may assign
                            ;; it or resume a continuation before we enter.
                            (result :car (lexical-home form))))
                       ((eq name (syntax-value (first form))) (recur form live nil))
                       ((loop-logic-p (syntax-value (first form))) (logic form live nil))
                       ((quoted-empty-p form) (literal nil))
                       ((loop-pair-op form)
                        (let* ((path (loop-pair-op form))
                               (x (value (second form) live)))
                          (if (eq (first path) :cons)
                              (let ((saved (if nested (result :copy x) x)))
                                (result :cons saved (value (third form) (cons saved live))))
                              (pair-result form path x))))
                       ((loop-vector-op form)
                        (operation (loop-vector-op form) (cdr form) live))
                       ((direct-local-p (syntax-value (first form)) (cdr form))
                        (operation :invoke (cdr form) live
                                   (list (result :car (lexical-home (syntax-value (first form)))))))
                       ((loop-negation-p form)
                        (loop-predicate "=" (value (second form) live) (literal +false+)))
                       (t
                        (let* ((left (value (second form) live))
                               (x (if nested (result :copy left) left)))
                          (loop-numeric-result node form x
                                               (value (third form) (cons x live))))))))
             (arm (node)
               (if node (tail node)
                   (progn (emit :copy answer (literal +unspecified+))
                          (emit :jump resume))))
             (conditional (test yes no)
               ;; Test the object once. Branching on NIL goes to the true
               ;; arm of NULL?, so emit the false arm first in that case.
               (let* ((form (syntax-value test))
                      (op (and (consp form) (first (loop-pair-op form))))
                      (other (gensym)))
                 (cond ((and (consp form) (loop-negation-p form))
                        (return-from conditional (conditional (second form) no yes)))
                       ((eq op :null)
                        (emit :branch-nil (value (second form) nil) other)
                        (rotatef yes no))
                       ((eq op :pair)
                        (emit :branch-nil (result :tag-test (value (second form) nil)
                                                  (literal t) :cons) other))
                       (t (emit :branch-eq (value test nil) (literal +false+) other)))
                 (arm yes)
                 (emit :label other)
                 (arm no)))
             (tail (node)
               (let* ((node (loop-tail-form node))
                      (form (syntax-value node))
                      (head (and (consp form) (syntax-value (car form)))))
                 (cond ((eq head (identifier "if"))
                        (conditional (second form) (third form) (fourth form)))
                       ((loop-logic-p head) (logic form nil t))
                       ((loop-let-p head) (bindings (cdr form)))
                       ((eq head (identifier "begin")) (tail-sequence (cdr form)))
                       ((eq head name) (recur form nil t))
                       ((member head exits)
                        (let ((fn (result :car (lexical-home head)))
                              (args (mapcar (lambda (arg) (value arg nil)) (cdr form))))
                          (apply #'emit :invoke answer (literal #'tail-call) fn args)
                          (emit :jump resume)))
                       (t (emit :copy answer (value node nil))
                          (emit :jump resume))))))
      (emit :label start)
      (emit :poll)
      (let ((plan (and (not nested) (double-loop-plan name params body))))
        (when plan (emit-double-loop plan slots start)))
      (tail body)
      (emit :label resume)
      (when nested
        (emit :poll)
        (emit :branch-eq top zero done)
        (let ((tag (home)))
          (restore tag)
          (loop for back in (reverse labels) for i from 0
                do (emit :branch-eq tag (literal i) back)))
        (emit :label done))
      answer)))

(defun loop-procedure (name params body shape &optional fallback exits (global t))
  ;; An alias can still invoke this procedure after a global SET! or
  ;; redefinition, and a prelude procedure the loop assumed may have been
  ;; redefined. Check once on entry, before any work. Only immutable
  ;; primitives and self calls are possible after the check.
  (let* ((egcl.xc::*helper-osr* (eq *tier* :auto))
         (*core-name* (body-name (symbol-name name) "closed loop"))
         (identity (and fallback global (list nil)))
         (guards *speculations*))
    (multiple-value-bind (fn captures)
        (compile-body (length params)
          (lambda ()
            (when fallback
              (let ((fast (gensym)) (slow (gensym)))
                (flet ((check (value expected)
                         (let ((ok (gensym)))
                           (emit :branch-eq value expected ok)
                           (emit :jump slow)
                           (emit :label ok))))
                  (when identity
                    (check (result :car (literal (gethash name *globals*)))
                           (result :car (literal identity))))
                  (loop for (cell . standard) in guards do
                    (check (result :car (literal cell)) (literal standard))))
                (emit :jump fast)
                (emit :label slow)
                (emit :return (apply #'result :invoke
                                     (let ((*speculating* nil)) (funcall fallback))
                                     (loop for i below (length params) collect i)))
                (emit :label fast)))
            (prog1 (emit-loop name params body (eq shape :nested) exits)
              ;; Every assumption the body made was already known when
              ;; the entry checks were emitted.
              (unless (subsetp *speculations* guards)
                (error "closed loop ~A assumed a procedure it did not check" name)))))
      (when identity (setf (car identity) fn))
      (unless (eq shape :leaf) (record-loop body fn))
      (close-body fn captures))))

(defun direct-definitions (definitions)
  ;; Prove each internal definition independently, including forward
  ;; references from siblings. A proof admits only primitives, reads of
  ;; captured cells, self recursion and already-proved outer procedures.
  ;; In particular, no cycle of direct calls can grow the native stack.
  (when (and definitions (not *direct*))
    (let ((outer (lexical-names)) (plans nil))
      (dolist (node definitions plans)
        (let* ((items (syntax-value node))
               (header (syntax-value (second items)))
               (name (definition-name (second items)))
               (init (and (not (consp header)) (third items) (syntax-value (third items))))
               (function (and (consp init) (eq (syntax-value (car init)) (identifier "lambda"))
                              (second init) init))
               (formals (if (consp header) (cdr header)
                            (and function (syntax-value (second function)))))
               (forms (if (consp header) (cddr items) (cddr function))))
          (when (and (not (member name *assigned-locals*))
                     (= 1 (length forms)) (listp formals) (null (last-tail formals))
                     (< (length formals) *argument-group-size*))
            (let ((params (mapcar #'variable-name formals)))
              (multiple-value-bind (shape exits)
                  (closed-loop-shape (car forms) name params outer)
                (when (and shape (null exits))
                  (push (list name params (car forms) shape) plans))))))))))

(defun closed-definition (node name formals forms global)
  (when (and (null (last-tail formals)) (= 1 (length forms)))
    ;; Only a global definition has a fallback to take when an assumed
    ;; prelude procedure was redefined.
    (let* ((*speculating* global) (*speculations* nil)
           (body (car forms)) (params (mapcar #'variable-name formals))
           (shape (closed-loop-shape body name params)))
      (when (or (eq shape :nested) (and (not global) (eq shape :tail)))
        (loop-procedure name params body shape
                        (and global (lambda () (procedure node formals forms))))))))

;; The LETREC form being compiled as a general procedure, which must not
;; be recognized as a closed loop again.
(defvar *general-loop* nil)

(defun general-loop (node count)
  ;; A procedure of COUNT arguments that applies the LETREC form NODE to
  ;; them through the ordinary call path. A closed loop falls back to it
  ;; when a prelude procedure it assumed has been redefined.
  (let ((formals (loop repeat count collect (at node (gensym "ARGUMENT"))))
        (*general-loop* node) (*speculating* nil))
    (procedure node formals (list (at node (cons node formals))))))

(defun closed-loop (head args next node)
  ;; NODE is the whole LETREC form.
  (when (and (not (eq node *general-loop*))
             (eq (syntax-value (first head)) (identifier "letrec"))
             (= (length head) 3))
    (let* ((bindings (syntax-value (second head)))
           (binding (and (= 1 (length bindings)) (syntax-value (car bindings))))
           (name (and binding (syntax-value (first binding))))
           (fn (and binding (syntax-value (second binding)))))
      (when (and (eq name (syntax-value (third head))) (consp fn)
                 (eq (syntax-value (first fn)) (identifier "lambda")) (= 3 (length fn)))
        (let ((formals (syntax-value (second fn))) (body (third fn)))
          (when (and (null (last-tail formals)) (= (length formals) (length args)))
            (let ((params (mapcar #'variable-name formals)) (key (gensym))
                  (*speculating* t) (*speculations* nil))
              (multiple-value-bind (shape exits)
                  (closed-loop-shape body name params (lexical-names))
                (when shape
                  (let ((guarded *speculations*))
                    (push (cons key
                                (loop-procedure name params body shape
                                                (and guarded
                                                     (lambda ()
                                                       (general-loop node (length params))))
                                                exits nil))
                          (builder-locals *body*))
                    ;; Initializers are ordinary expressions and can still
                    ;; suspend. A loop that may fall back can return a
                    ;; transfer, so it is called like any procedure.
                    (let ((*speculating* nil))
                      (application args next :ready (list key)
                                   :direct (and (null exits) (null guarded))))))))))))))
