;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Scheme bindings name cells so a read snapshots the value before the
;; next operand runs.
(defvar *globals*)
(defparameter +unspecified+ :unspecified)

;; A tail call returns the next procedure and its arguments to the
;; nearest ordinary caller. That caller owns a single dispatch loop,
;; even if the next procedure has a different number of stack arguments.
(defstruct (transfer (:constructor transfer (procedure arguments)))
  procedure arguments)

(defun tail-call (procedure &rest arguments)
  (transfer procedure arguments))

(defun scheme-apply (procedure first &rest rest)
  (let ((args (if rest (append (cons first (butlast rest)) (car (last rest))) first)))
    (unless (and (listp args) (list-length args)) (error "apply needs a finite list"))
    (transfer procedure args)))

(defvar *continuation*)
(defvar *continuation-peak* nil)

(defun note-depth ()
  ;; Only the diagnostic run pays for walking a chain. Ordinary programs
  ;; must be able to push a non-tail call in constant time.
  (when *continuation-peak*
    (setf *continuation-peak* (max *continuation-peak* (length *continuation*)))))

;; The tail of the chain is immutable. Popping changes only the current
;; pointer, so an escaped continuation can be invoked more than once.
(defun push-next (next)
  (push next *continuation*)
  (note-depth)
  nil)

(defstruct (packet (:constructor packet (values))) values)

(defun scheme-values (&rest args)
  (if (and args (null (cdr args))) (car args) (packet args)))

(defun call-with-values (producer consumer)
  (push-next (lambda (answer)
               (transfer consumer (if (packet-p answer) (packet-values answer) (list answer)))))
  (tail-call producer))

(defvar *winds*)

(defun dynamic-wind (before thunk after)
  (let ((outer *winds*))
    (push-next
     (lambda (ignored)
       (declare (ignore ignored))
       (push (cons before after) *winds*)
       (push-next
        (lambda (answer)
          (setf *winds* outer)
          (push-next (lambda (ignored) (declare (ignore ignored)) answer))
          (tail-call after)))
       (tail-call thunk)))
    (tail-call before)))

;; Run exits from the inside out and entries from the outside in. The
;; common tail names extents that stay active. Every hook runs through
;; the ordinary dispatch loop so it too may capture or resume a chain.
(defun switch-winds (target answer)
  (let ((enter (loop for tail on target
                     when (eq (cdr tail) *winds*) return tail)))
    (cond ((eq target *winds*) answer)
          (enter
           (push-next (lambda (ignored)
                        (declare (ignore ignored))
                        (setf *winds* enter)
                        (switch-winds target answer)))
           (tail-call (caar enter)))
          (t
           (let ((leaving (pop *winds*)))
             (push-next (lambda (ignored)
                          (declare (ignore ignored))
                          (switch-winds target answer)))
             (tail-call (cdr leaving)))))))

;; A handler is active only inside its dynamic extent. Reuse the same
;; entry and exit machinery for normal returns and continuation jumps.
(defvar *handlers*)

(defun with-handlers (handlers thunk)
  (let ((outer *handlers*))
    (dynamic-wind (lambda () (setf *handlers* handlers))
                  thunk
                  (lambda () (setf *handlers* outer)))))

(defun with-exception-handler (handler thunk)
  (with-handlers (cons handler *handlers*) thunk))

(defstruct (scheme-error (:constructor scheme-error (message irritants &optional kind)))
  message irritants kind)
(defstruct (uncaught (:constructor uncaught (object))) object)

(defun signal-exception (object continuable)
  (cond (*handlers*
         (let ((handler (car *handlers*)))
           (with-handlers (cdr *handlers*)
             (lambda ()
               (unless continuable
                 (push-next (lambda (ignored)
                              (declare (ignore ignored))
                              (signal-exception
                               (scheme-error "handler returned from raise" (list object)) nil))))
               (tail-call handler object)))))
        (t
         (setf *continuation* nil)
         (push-next (lambda (ignored)
                      (declare (ignore ignored))
                      (uncaught object)))
         (switch-winds nil +unspecified+))))

(defun call/cc (procedure)
  (let ((saved *continuation*) (winds *winds*))
    (tail-call procedure
               (lambda (&rest answers)
                 (setf *continuation* saved)
                 (note-depth)
                 (switch-winds winds (apply #'scheme-values answers))))))

;; GUARD evaluates its clauses outside the body's dynamic extent. If
;; no clause matches, resume the original handler to raise again there.
(defun scheme-guard (handler body)
  (push-next (lambda (thunk) (tail-call thunk)))
  (call/cc
   (lambda (escape)
     (push-next (lambda (answer) (lambda () answer)))
     (with-exception-handler
      (lambda (condition)
        (push-next (lambda (ignored)
                     (declare (ignore ignored))
                     (signal-exception condition t)))
        (call/cc
         (lambda (retry)
           (tail-call escape
                      (lambda ()
                        (tail-call handler condition
                                   (lambda () (tail-call retry +unspecified+))))))))
      body))))

(defun dispatch (value)
  (loop
    (cond ((transfer-p value)
           (unless (functionp (transfer-procedure value))
             (error "expected a Scheme procedure"))
           (setf value (apply (transfer-procedure value) (transfer-arguments value))))
          (*continuation* (setf value (funcall (pop *continuation*) value)))
          (t (return value)))))

;; Catch failures outside the dispatch loop. A primitive can fail while
;; winds and handlers are still active. Keep them until Scheme has had
;; a chance to handle the error or run every applicable cleanup.
(defun finish-call (value)
  (loop
    (handler-case
        (progn (setf value (dispatch value)) (return))
      (error (condition)
        (setf value (signal-exception (scheme-error (princ-to-string condition) nil) nil)))))
  (when (uncaught-p value)
    (let ((object (uncaught-object value)))
      (if (scheme-error-p object)
          (error "~A" (scheme-error-message object))
          (error "uncaught Scheme exception ~A" object))))
  value)

(defun fail (node message &rest args)
  (error "~A: ~A" (syntax-location node) (apply #'format nil message args)))

(defun name-p (value)
  (and (symbolp value)
       (or (null (symbol-package value))
           (eq (symbol-package value) (find-package :evergreen.scheme.names)))))

(defun variable-name (node)
  (let ((value (syntax-value node)))
    (unless (name-p value) (fail node "expected an identifier"))
    value))

(defun proper-items (node)
  (let ((value (syntax-value node)))
    (unless (null (last-tail value)) (fail node "expected a proper list"))
    value))

(defun last-tail (value)
  (loop while (consp value) do (setf value (cdr value)))
  value)

(defun datum (node)
  ;; Register each container before converting its children. A back
  ;; reference then resolves to the same partially populated object.
  (let ((copies (make-hash-table :test 'eq)))
    (labels ((walk (value)
               (cond ((syntax-p value) (walk (syntax-value value)))
                     ;; Marks distinguish bindings during expansion only.
                     ((and (symbolp value) (null (symbol-package value)))
                      (identifier (symbol-name value)))
                     ((datum-label-p value) (walk (datum-label-target value)))
                     ((gethash value copies))
                     ((consp value)
                      (let ((pair (cons nil nil)))
                        (setf (gethash value copies) pair
                              (car pair) (walk (car value))
                              (cdr pair) (walk (cdr value)))
                        pair))
                     ((simple-vector-p value)
                      (let ((v (make-array (length value))))
                        (setf (gethash value copies) v)
                        (dotimes (i (length value) v)
                          (setf (svref v i) (walk (svref value i))))))
                     (t value))))
      (walk node))))

(defun cell (node)
  (let ((name (variable-name node)))
    (or (lexical-home name)
        (let ((binding (or (gethash name *globals*)
                           (and (null (symbol-package name)) (get name 'library-cell)))))
          (unless binding (fail node "unbound variable ~A" (symbol-name name)))
          (literal binding)))))

(defun compile-sequence (forms next)
  (if (cdr forms)
      (expression (car forms)
                  (lambda (ignored)
                    (declare (ignore ignored))
                    (compile-sequence (cdr forms) next)))
      (if forms (expression (car forms) next) (deliver (literal +unspecified+) next))))

(defvar *internal-definitions* :top-level)
(defvar *assigned-locals* nil)
(defvar *direct-locals* nil)

(defun direct-local-p (head args)
  (let ((entry (assoc head *direct-locals*)))
    (and entry (= (length args) (length (second entry))))))

(defun assigned-locals (body)
  ;; Expansion has given each local a unique symbol. Include assignments
  ;; in nested closures, even if we cannot tell whether they will run.
  (let ((names nil))
    (labels ((walk (node)
               (let ((form (syntax-value node)))
                 (when (consp form)
                   (let ((op (syntax-value (first form))))
                     (unless (eq op (identifier "quote"))
                       (when (and (eq op (identifier "set!")) (consp (cdr form)))
                         (pushnew (syntax-value (second form)) names))
                       (loop for tail = form then (cdr tail) while (consp tail)
                             do (walk (car tail)))))))))
      (mapc #'walk body))
    names))

(defun definition-name (header)
  (let ((value (syntax-value header)))
    (variable-name (if (consp value) (car value) header))))

(defun procedure-body (body)
  ;; Allocate cells before compiling any initializer. The procedures in
  ;; mutually recursive definitions all need to see each other.
  (let ((*internal-definitions* nil) (names nil))
    (loop for form in body for items = (syntax-value form)
          while (and (consp items) (eq (syntax-value (car items)) (identifier "define")))
          do (unless (cdr (proper-items form)) (fail form "missing definition"))
             (let ((name (definition-name (second items))))
               (when (member name names) (fail form "duplicate definition"))
               (push name names)
               (push form *internal-definitions*)
               (push (cons name (result :cons (literal +unspecified+) (literal nil)))
                     (builder-locals *body*))))
    (let* ((*assigned-locals* (and names (assigned-locals body)))
           (*direct-locals* (append (direct-definitions *internal-definitions*)
                                    *direct-locals*)))
      (compile-sequence body nil))))

(defun variadic (function required)
  (lambda (&rest args)
    (when (< (length args) required) (error "too few arguments"))
    (transfer function (append (subseq args 0 required) (list (nthcdr required args))))))

(defun procedure (node params body)
  (unless body (fail node "missing procedure body"))
  (let* ((rest (last-tail params))
         (fixed (loop for tail = params then (cdr tail) while (consp tail) collect (car tail)))
         (all (if rest (append fixed (list rest)) fixed))
         (fn (closure (length all)
               (lambda ()
                 (loop for param in all for i from 0 for name = (variable-name param) do
                   (when (assoc name (builder-locals *body*)) (fail param "duplicate parameter"))
                   (push (cons name (result :cons i (literal nil))) (builder-locals *body*)))
                 (procedure-body body)))))
    (if rest (result :invoke (literal #'variadic) fn (literal (length fixed))) fn)))

(defun parallel-let (node args next)
  (unless args (fail node "missing bindings"))
  (let ((names nil) (initializers nil) (key (gensym)))
    (dolist (binding (proper-items (car args)))
      (let ((pair (proper-items binding)))
        (unless (= (length pair) 2) (fail binding "expected a name and initializer"))
        (push (first pair) names)
        (push (second pair) initializers)))
    (push (cons key (procedure node (nreverse names) (cdr args))) (builder-locals *body*))
    (application (nreverse initializers) next :ready (list key))))

;; NEXT is a compiler callback accepting the home for a result. For a
;; literal or variable, continue generating in the current body. Across
;; calls, emit the remaining work once as a native, one-argument closure.
;; A NIL callback means that the form is in tail position.
(defun deliver (value next)
  (if next (funcall next value) value))

(defun save-next (next)
  (when next
    (result :invoke (literal #'push-next)
            (closure 1 (lambda () (funcall next 0))))))

(defun branch (test next yes no)
  ;; Both branches share a single continuation. Never duplicate the
  ;; rest of the enclosing program for each path through a conditional.
  (save-next next)
  (let ((dst (home)) (otherwise (gensym)) (done (gensym)))
    (emit :branch-eq test (literal +false+) otherwise)
    (emit :copy dst (funcall yes))
    (emit :jump done)
    (emit :label otherwise)
    (emit :copy dst (funcall no))
    (emit :label done)
    dst))

(defun conditional (node args next)
  (unless (<= 2 (length args) 3) (fail node "expected two or three operands for if"))
  (expression (first args)
    (lambda (test)
      (branch test next
              (lambda () (expression (second args) nil))
              (lambda () (if (third args) (expression (third args) nil) (literal +unspecified+)))))))

(defun short-circuit (args next and-p)
  (cond ((null args) (deliver (literal (if and-p +true+ +false+)) next))
        ((null (cdr args)) (expression (first args) next))
        (t
         (expression (first args)
           (lambda (test)
             (let ((keep (lambda () test))
                   (more (lambda () (short-circuit (rest args) nil and-p))))
               (branch test next (if and-p more keep) (if and-p keep more))))))))

(defun clauses (args next &optional fallback)
  (unless args
    (return-from clauses
      (if fallback (application nil next :ready (list fallback))
          (deliver (literal +unspecified+) next))))
  (let ((clause (proper-items (first args))))
    (unless clause (fail (first args) "empty cond clause"))
    (cond ((and (eq (syntax-value (car clause)) (identifier "else"))
                (not (lexical-home (identifier "else"))))
           (when (cdr args) (fail (first args) "else must come last"))
           (compile-sequence (cdr clause) next))
          (t
           (expression (car clause)
             (lambda (test)
               (branch test next
                       (lambda ()
                         (cond ((null (cdr clause)) test)
                               ((and (eq (syntax-value (second clause)) (identifier "=>"))
                                     (not (lexical-home (identifier "=>"))))
                                (unless (= (length clause) 3) (fail (car args) "invalid => clause"))
                                (let ((key (gensym)))
                                  (push (cons key test) (builder-locals *body*))
                                  (expression (third clause)
                                    (lambda (receiver)
                                      (result :invoke (literal #'tail-call)
                                              receiver (lexical-home key))))))
                               (t (compile-sequence (cdr clause) nil))))
                       (lambda () (clauses (cdr args) nil fallback)))))))))

(defun guard-form (node args next)
  (unless (cdr args) (fail node "missing guard body"))
  (let* ((spec (proper-items (car args)))
         (name (if spec (variable-name (car spec)) (fail node "missing guard variable")))
         (handler
           (closure 2
             (lambda ()
               (let ((key (gensym)) (*internal-definitions* nil))
                 (push (cons key 1) (builder-locals *body*))
                 (push (cons name (result :cons 0 (literal nil))) (builder-locals *body*))
                 (clauses (cdr spec) nil key)))))
         (body (procedure node nil (cdr args))))
    (save-next next)
    (result :invoke (literal #'tail-call) (literal #'scheme-guard) handler body)))

(defun sequential-let (node args next)
  (unless (cdr args) (fail node "missing let* body"))
  (let ((pairs (proper-items (first args))))
    (if (null (cdr pairs))
        (parallel-let node args next)
        (let* ((loc (syntax-location node))
               (rest (make-syntax :location loc :value (cdr pairs)))
               (inner (make-syntax :location loc
                        :value (list* (car (syntax-value node)) rest (cdr args)))))
          (parallel-let node
                        (list (make-syntax :location loc :value (list (first pairs))) inner)
                        next)))))

(defun recursive-let (node args next)
  ;; Leading internal definitions already provide the shared cells
  ;; and left-to-right initialization needed by letrec*.
  (unless (cdr args) (fail node "missing letrec body"))
  (let ((definitions
          (loop for binding in (proper-items (first args))
                for pair = (proper-items binding)
                for loc = (syntax-location binding)
                do (unless (= (length pair) 2) (fail binding "invalid recursive binding"))
                collect (make-syntax :location loc
                          :value (cons (make-syntax :location loc :value (identifier "define"))
                                       pair))))
        (key (gensym)))
    (push (cons key (procedure node nil (append definitions (cdr args)))) (builder-locals *body*))
    (application nil next :ready (list key))))

(defun define-binding (node args next)
  (unless (and args (cdr args)) (fail node "missing definition"))
  (let* ((header (first args))
         (signature (when (consp (syntax-value header)) (syntax-value header)))
         (name (definition-name header))
         (global (eq *internal-definitions* :top-level)))
    (unless (or global (member node *internal-definitions*))
      (fail node "definition outside the start of a body"))
    (unless (or signature (= 2 (length args))) (fail node "extra definition operands"))
    (when global
      (unless (gethash name *globals*)
        (setf (gethash name *globals*) (list +unspecified+))))
    (flet ((store (value)
             (emit :cell-store (if global (literal (gethash name *globals*)) (lexical-home name)) value)
             (deliver (literal +unspecified+) next)))
      (let ((plan (assoc name *direct-locals*)))
        (cond
          (plan (store (apply #'loop-procedure plan)))
          (signature
           (store (or (and (or global (not (member name *assigned-locals*)))
                           (closed-definition node name (cdr signature) (cdr args) global))
                      (procedure node (cdr signature) (cdr args)))))
          (t (expression (second args) #'store)))))))

(defvar *standard-definitions* nil)
(defvar *imported-bindings* nil)

(defun standard-procedure (name)
  ;; Match the immutable library cell, not just its spelling. In particular,
  ;; an import can rename subtraction to +, or the REPL can redefine +.
  (when (and *imported-bindings* *standard-definitions*)
    (let ((binding (gethash name *imported-bindings*))
          (private (gethash name *standard-definitions*)))
      (when (and binding private (eq binding (gethash name *globals*))
                 (eq binding (get private 'library-cell)))
        (car binding)))))

(defun standard-binary (name op)
  (and (member op '("+" "-" "*" "/" "=" "<" ">" "<=" ">=") :test #'equal)
       (standard-procedure name)))

(defun numeric-result (fn x y location)
  (if (eq fn #'+)
      (progn
        (result :invoke (literal #'evergreen.core::builtin-add-p)
                (literal fn) x y (literal location))
        (result :add x y))
      (result :invoke (literal fn) x y)))

(defun direct-binary (args next combine)
  ;; Either operand can still capture the continuation. The primitive
  ;; itself returns exactly one value and never calls back into Scheme.
  (expression (first args)
    (lambda (x)
      (let ((key (gensym)))
        (push (cons key x) (builder-locals *body*))
        (expression (second args)
          (lambda (y)
            (deliver (funcall combine (lexical-home key) y) next)))))))

(defun argument-group (earlier &rest items)
  (cons items earlier))

(defun grouped-call (earlier &rest items)
  ;; Never splice a group in place. A continuation saved during a later
  ;; operand can use the same prefix more than once.
  (dolist (group earlier)
    (setf items (append group items)))
  (transfer (car items) (cdr items)))

;; Bound both outgoing arguments and temporaries in each compiled body.
;; Each group can include several homes per expression and a closure.
(defparameter *argument-group-size* 64)

(defun application (forms next &key ready add-location earlier direct)
  ;; A later operand may capture the current continuation. Bind each
  ;; computed operand to a private name so the ordinary closure machinery
  ;; can carry the value across that call without re-evaluating it.
  (flet ((group (fn)
           (apply #'result :invoke (literal fn)
                  (if earlier (lexical-home earlier) (literal nil))
                  (mapcar #'lexical-home (reverse ready)))))
    (cond ((and forms (>= (length ready) *argument-group-size*))
           (save-next
            (lambda (prefix)
              (let ((key (gensym)))
                (push (cons key prefix) (builder-locals *body*))
                (application forms next :earlier key))))
           (group #'argument-group))
          (forms
           (expression (car forms)
             (lambda (home)
               (let ((key (gensym)))
                 (push (cons key home) (builder-locals *body*))
                 (application (cdr forms) next :ready (cons key ready)
                              :add-location add-location :earlier earlier :direct direct)))))
          (direct
           ;; Operands may have suspended. The callee itself cannot suspend
           ;; or return a transfer, so its answer is available immediately.
           (deliver (apply #'result :invoke (mapcar #'lexical-home (reverse ready))) next))
          (t
           (save-next next)
           (if earlier
               (group #'grouped-call)
               (let ((homes (mapcar #'lexical-home (reverse ready))))
                 (flet ((call () (apply #'result :invoke (literal #'tail-call) homes)))
                   (if add-location (binary-add homes add-location #'call) (call)))))))))

(defun expression (node next)
  (let ((value (syntax-value node)))
    (cond ((name-p value) (deliver (result :car (cell node)) next))
          ((null value) (fail node "empty application"))
          ((datum-label-p value) (fail node "label reference outside a datum"))
          ((simple-vector-p value) (deliver (literal (datum node)) next))
          ((atom value) (deliver (literal value) next))
          (t
           (let* ((items (proper-items node)) (args (rest items))
                  (head (syntax-value (first items)))
                  (op (and (name-p head) (not (lexical-home head)) (symbol-name head)))
                  (binary (and op (= 2 (length args)) (standard-binary head op)))
                  (path (and op (loop-pair-op items))))
             (cond
               ((equal op "quote")
                (unless (= (length args) 1) (fail node "quote takes one operand"))
                (deliver (literal (datum (first args))) next))
               ((equal op "if") (conditional node args next))
               ((equal op "begin") (compile-sequence args next))
               ((equal op "guard") (guard-form node args next))
               ((equal op "let*") (sequential-let node args next))
               ((equal op "cond") (clauses args next))
               ((equal op "and") (short-circuit args next t))
               ((equal op "or") (short-circuit args next nil))
               ((member op '("letrec" "letrec*") :test #'equal) (recursive-let node args next))
               ((equal op "let") (parallel-let node args next))
               ((equal op "lambda")
                (unless args (fail node "missing lambda parameters"))
                (let* ((formals (first args)) (params (syntax-value formals)))
                  (unless (or (listp params) (name-p params))
                    (fail formals "invalid parameter list"))
                  (deliver (procedure node (if (name-p params) formals params) (rest args)) next)))
               ((equal op "define") (define-binding node args next))
               ((equal op "set!")
                (unless (= 2 (length args)) (fail node "set! takes two operands"))
                (expression (second args)
                  (lambda (value)
                    (emit :cell-store (cell (first args)) value)
                    (deliver (literal +unspecified+) next))))
               (binary
                (direct-binary args next
                  (lambda (x y) (numeric-result binary x y (syntax-location node)))))
               ((and op (loop-negation-p items))
                ;; The operand may suspend, but the imported NOT only
                ;; compares its result with Scheme #f. Even () is true.
                (expression (first args)
                  (lambda (x) (deliver (loop-predicate "=" x (literal +false+)) next))))
               (path
                (if (eq (first path) :cons)
                    (direct-binary args next (lambda (x y) (result :cons x y)))
                    (expression (first args)
                      (lambda (x) (deliver (pair-result items path x) next)))))
               ((direct-local-p head args) (application items next :direct t))
               ((and (consp head) (closed-loop head args next)))
               (t (application items next :add-location
                               (when (and (equal op "+") (= (length args) 2))
                                 (syntax-location node))))))))))

(defvar *building-program* nil)
(defvar *program-forms* nil)

(defun run-compiled-form (entry)
  (let ((*continuation* nil) (*winds* nil) (*handlers* nil))
    (finish-call (funcall entry))))

(defun execute-form (node)
  (let* ((*core-name* 'scheme)
         (entry (compile-body 0 (lambda () (expression node nil)))))
    ;; The same path handles library initializers and program forms.
    ;; Save their compiled closures in dependency order without running
    ;; the user's code, even for libraries imported through other libraries.
    (if *building-program*
        (progn (push (cons (syntax-location node) entry) *program-forms*) +unspecified+)
        (run-compiled-form entry))))

(defun arity-dispatcher (arities)
  (lambda (&rest procedures)
    (lambda (&rest args)
      (loop with count = (length args)
            for (fixed . rest) in arities for fn in procedures
            when (if rest (>= count fixed) (= count fixed))
              return (transfer fn args)
            finally (error "no case-lambda clause accepts ~D arguments" count)))))
