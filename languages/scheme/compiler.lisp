;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Scheme bindings name cells so a read snapshots the value before the
;; next operand runs.
(defvar *globals*)
(defparameter +unspecified+ :unspecified)

;; A tail call returns the next procedure and its arguments to the
;; nearest ordinary caller. That caller owns a single dispatch loop,
;; even if the next procedure has a different number of stack arguments.
(defstruct (transfer (:constructor make-transfer (procedure arguments)))
  procedure arguments)

;; A direct build (eg2-qt2r) compiles Scheme calls as native calls
;; and tail jumps. Continuations then live on the native stack and
;; call/cc can only escape outward.
;; EGSCM_DIRECT=0 builds the trampolined variant instead, for comparison.
(defvar *direct* (not (equal (egcl-ext:getenv "EGSCM_DIRECT") "0")))
(defvar *pending* nil)

(defun transfer (procedure arguments)
  (if *direct* (apply #'defer-call procedure arguments) (make-transfer procedure arguments)))

;; A native tail call jumps with at most six arguments. A longer one, and
;; APPLY, instead hand the callee and its arguments to the nearest
;; caller that is waiting for a value. Compiled code compares the result
;; of every such call with this marker.
(defvar +pending+ (list :pending))
(defvar *pending-procedure* nil)
(defvar *pending-arguments* nil)

(defun defer-call (procedure &rest arguments)
  (setf *pending-procedure* procedure *pending-arguments* arguments)
  +pending+)

(defun run-pending ()
  ;; Each deferred call returns here before the next begins, so a chain
  ;; of them runs in constant stack. FUNCALL keeps no saved packet.
  (loop
    (let ((f *pending-procedure*) (args *pending-arguments*))
      (setf *pending-procedure* nil *pending-arguments* nil)
      (let ((value (case (length args)
                     (0 (funcall f))
                     (1 (funcall f (first args)))
                     (2 (funcall f (first args) (second args)))
                     (3 (funcall f (first args) (second args) (third args)))
                     (4 (funcall f (first args) (second args) (third args) (fourth args)))
                     (t (apply f args)))))
        (unless (eq value +pending+) (return value))))))

;; Call a Scheme procedure from Lisp and wait for its value.
(defmacro scall (function &rest arguments)
  (let ((value (gensym)))
    `(let ((,value (funcall ,function ,@arguments)))
       (if (eq ,value +pending+) (run-pending) ,value))))

;; A runtime helper written for the dispatcher saves work with PUSH-NEXT
;; and returns a transfer. Run the same steps in the same order here.
(defun settle (thunk)
  (let ((*pending* nil))
    (let ((value (funcall thunk)))
      (loop while *pending* do (setf value (funcall (pop *pending*) value)))
      value)))

(defmacro settled (&body body)
  `(if *direct* (settle (lambda () ,@body)) (progn ,@body)))

(defun tail-call (procedure &rest arguments)
  (transfer procedure arguments))

(defun scheme-apply (procedure first &rest rest)
  (let ((args (if rest (append (cons first (butlast rest)) (car (last rest))) first)))
    (unless (and (listp args) (list-length args)) (error "apply needs a finite list"))
    (transfer procedure args)))

(defvar *continuation*)
(defvar *base-limit*)
(defvar *base-depth*)
(defvar *live-konts*)
(defvar *continuation-peak* nil)

(defun note-depth ()
  ;; Only the diagnostic run pays for walking a chain. Ordinary programs
  ;; must be able to push a non-tail call in constant time.
  (when *continuation-peak*
    (setf *continuation-peak* (max *continuation-peak* (length *continuation*)))))

;; The tail of the chain is immutable. Popping changes only the current
;; pointer, so an escaped continuation can be invoked more than once.
(defun push-next (next)
  (if *direct*
      (push next *pending*)
      (progn (push next *continuation*) (note-depth)))
  nil)

(defstruct (packet (:constructor packet (values))) values)

(defun scheme-values (&rest args)
  (if (and args (null (cdr args))) (car args) (packet args)))

(defun call-with-values (producer consumer)
  (when *direct* (return-from call-with-values (direct-call-with-values producer consumer)))
  (settled
  (push-next (lambda (answer)
               (transfer consumer (if (packet-p answer) (packet-values answer) (list answer)))))
  (tail-call producer)))

(defvar *winds*)

(defun dynamic-wind (before thunk after)
  (when *direct* (return-from dynamic-wind (direct-dynamic-wind before thunk after)))
  (settled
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
    (tail-call before))))

;; Run exits from the inside out and entries from the outside in. The
;; common tail names extents that stay active. Every hook runs through
;; the ordinary dispatch loop so it too may capture or resume a chain.
(defun switch-winds (target answer)
  (when *direct* (direct-switch-winds target) (return-from switch-winds answer))
  (settled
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
             (tail-call (cdr leaving))))))))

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
  (when *direct* (return-from signal-exception (direct-signal-exception object continuable)))
  (settled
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
                      (if *direct*
                          (throw 'scheme-top (uncaught object))
                          (uncaught object))))
         (switch-winds nil +unspecified+)))))

(defun call/cc (procedure)
  (when *direct* (return-from call/cc (direct-call/cc procedure)))
  (let ((saved *continuation*) (winds *winds*))
    (tail-call procedure
               (lambda (&rest answers)
                 (setf *continuation* saved)
                 (note-depth)
                 (switch-winds winds (apply #'scheme-values answers))))))

;; GUARD evaluates its clauses outside the body's dynamic extent. If
;; no clause matches, resume the original handler to raise again there.
(defun scheme-guard (handler body)
  (when *direct* (return-from scheme-guard (direct-guard handler body)))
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
(defun finish-direct (entry)
  (finish-call
   (catch 'scheme-top
     (handler-bind
         ((error (lambda (condition)
                   (throw 'scheme-top
                     (signal-exception (scheme-error (princ-to-string condition) nil) nil)))))
       ;; A continuation whose frames have returned is entered from
       ;; here: its caller unwinds to this frame, which calls the base
       ;; again to put the frames back above it.
       (let ((thunk entry))
         (loop
           (let ((again (catch 'scheme-reinstate
                          (return (scheme-base thunk)))))
             (setf thunk (let ((k (car again)) (value (cdr again)))
                           (lambda () (reinstate-kont k value)))))))))))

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
;; Direct builds keep a never-assigned local in its home, with no cell.
(defvar *assigned* :unknown)
(defvar *unboxed* nil)
(defvar *arm-value* nil)

(defun arm-next ()
  (and *arm-value* #'identity))

(defun finish (value)
  (unless (eq value :done) (emit :return value))
  :done)

(defun bind-home (name home)
  (cond ((and *direct* (listp *assigned*) (not (member name *assigned*)))
         (push name *unboxed*)
         (push (cons name home) (builder-locals *body*)))
        (t (push (cons name (result :cons home (literal nil))) (builder-locals *body*)))))

(defun variable-value (node)
  (let ((name (variable-name node)))
    (or (and *direct* (member name *unboxed*) (lexical-home name))
        (result :car (cell node)))))

;; A program file is read whole before any of it runs. KNOWN-PROCEDURES
;; then finds the top-level procedures that are defined once and never
;; assigned, so a call to one always reaches that definition. The table
;; maps each to T once its body is shown never to return the deferred
;; call marker.
(defvar *known-procedures* nil)
;; The known procedure being compiled: its name, its body, the marker
;; checks emitted after calls to itself, and whether it may return the
;; marker after all.
(defvar *open-procedure* nil)

(defun known-procedures (forms)
  (let ((defined (make-hash-table :test 'eq)) (assigned (make-hash-table :test 'eq))
        (candidates nil) (unknown nil))
    (labels ((value (x) (if (syntax-p x) (syntax-value x) x))
             (items (x)
               (loop for tail = (value x) then (value (cdr tail))
                     while (consp tail) collect (car tail)))
             (proper-names-p (x)
               (loop for tail = (value x) then (value (cdr tail))
                     while (consp tail)
                     always (name-p (value (car tail)))
                     finally (return (null tail))))
             (spelled (x &rest names)
               (let ((v (value x)))
                 (and (name-p v) (member (symbol-name v) names :test #'equal))))
             (names-in (x)
               (let ((v (value x)))
                 (cond ((name-p v) (incf (gethash v defined 0) 2))
                       ((simple-vector-p v) (map nil #'names-in v))
                       ((consp v) (names-in (car v)) (names-in (cdr v))))))
             (walk (x in-syntax)
               (let ((v (value x)))
                 (cond ((name-p v)
                        (let ((text (symbol-name v)))
                          ;; These can define or assign a name this scan
                          ;; cannot see.
                          (when (or (member text '("eval" "load" "environment"
                                                   "interaction-environment" "include"
                                                   "include-ci" "define-library")
                                            :test #'equal)
                                    (and in-syntax
                                         (or (equal text "set!") (eql 0 (search "define" text)))))
                            (setf unknown t))))
                       ((simple-vector-p v) (loop for item across v do (walk item in-syntax)))
                       ((consp v)
                        (let ((form (items x)))
                          (cond ((and (spelled (first form) "set!") (cdr form)
                                      (name-p (value (second form))))
                                 (setf (gethash (value (second form)) assigned) t))
                                ((and (spelled (first form) "define") (cdr form))
                                 (let ((target (value (second form))))
                                   (when (consp target) (setf target (value (car target))))
                                   (when (name-p target) (incf (gethash target defined 0)))))
                                ((spelled (first form) "define-record-type" "define-values")
                                 (names-in x))
                                ((spelled (first form) "define-syntax" "let-syntax" "letrec-syntax")
                                 (setf in-syntax t form (rest form))))
                          (dolist (item form) (walk item in-syntax))
                          (let ((tail (last-tail v)))
                            (when tail (walk tail in-syntax))))))))
             (top (x)
               (let ((form (items x)))
                 (cond ((spelled (first form) "begin") (mapc #'top (rest form)))
                       ((spelled (first form) "import")
                        ;; A renamed or prefixed import can respell SET!, and
                        ;; another library's macros can assign.
                        (dolist (set (rest form))
                          (unless (and (spelled (first (items set)) "scheme")
                                       (proper-names-p set))
                            (setf unknown t))))
                       ((and (spelled (first form) "define") (cddr form))
                        (let ((target (value (second form))))
                          (cond ((and (consp target) (proper-names-p target))
                                 (push (value (car target)) candidates))
                                ((and (name-p target) (null (cdddr form)))
                                 (let ((init (items (third form))))
                                   (when (and (spelled (first init) "lambda") (cddr init)
                                              (listp (value (second init)))
                                              (proper-names-p (second init)))
                                     (push target candidates)))))))))))
      (dolist (form forms) (top form) (walk form nil))
      (let ((known (make-hash-table :test 'eq)))
        (unless unknown
          (dolist (name candidates)
            (when (and (eql 1 (gethash name defined)) (not (gethash name assigned)))
              (setf (gethash name known) nil))))
        ;; The second value says whether the program leaves a name alone:
        ;; it neither defines nor assigns it, and nothing it uses could.
        (values (and (plusp (hash-table-count known)) known)
                (unless unknown
                  (lambda (name)
                    (not (or (gethash name defined) (gethash name assigned))))))))))

;; For the program being run, a predicate for the names it never defines
;; or assigns, from KNOWN-PROCEDURES.
(defvar *untouched-names* nil)

;; The same for the internal definitions of the top-level form being
;; compiled that are never assigned. Expansion gave each a unique name.
(defvar *local-procedures* nil)

;; For a known procedure, the positions of the parameters it only ever
;; calls, or passes in such a position to a known procedure. A
;; continuation passed there is not kept past the call.
(defvar *called-parameters* (make-hash-table :test 'eq :weakness :key))

(defun mentions-p (name node)
  (let ((form (if (syntax-p node) (syntax-value node) node)))
    (cond ((eq form name) t)
          ((consp form) (or (mentions-p name (car form)) (mentions-p name (cdr form))))
          ((simple-vector-p form) (some (lambda (item) (mentions-p name item)) form)))))

(defun kept-p (name node)
  ;; Whether evaluating NODE can keep the value of NAME: store it, return
  ;; it, close over it, or hand it to a procedure not known to only call
  ;; it. Any form this does not understand counts as keeping it.
  (let ((form (syntax-value node)))
    (cond ((eq form name) t)
          ((atom form) nil)
          ((last-tail form) (mentions-p name node))
          (t
           (let* ((head (syntax-value (first form)))
                  (op (and (name-p head) (not (lexical-home head)) (symbol-name head))))
             (cond ((equal op "quote") nil)
                   ((equal op "cond")
                    ;; A clause is a list of expressions, not a call.
                    (loop for clause in (rest form)
                          for items = (syntax-value clause)
                          thereis (or (not (listp items)) (last-tail items)
                                      (some (lambda (item) (kept-p name item)) items))))
                   ((member op '("if" "begin" "and" "or" "when" "unless") :test #'equal)
                    (some (lambda (item) (kept-p name item)) (rest form)))
                   ;; The other forms the compiler itself takes apart bind,
                   ;; assign or close over names.
                   ((member op '("lambda" "define" "let" "let*" "letrec" "letrec*" "set!" "guard")
                            :test #'equal)
                    (mentions-p name node))
                   (t
                    (or (and (not (name-p head)) (kept-p name (first form)))
                        (loop for arg in (rest form) for i from 0
                              thereis (if (eq (syntax-value arg) name)
                                          (not (and (name-p head) (not (eq head name))
                                                    (known-callee head)
                                                    (member i (gethash head *called-parameters*))))
                                          (kept-p name arg)))))))))))

(defun note-called-parameters (self params body)
  ;; Start from every parameter and drop those the body may keep, until
  ;; none drops. A parameter passed back to SELF is judged by the
  ;; position it lands in.
  (let ((names (mapcar #'syntax-value params)))
    (setf (gethash self *called-parameters*)
          (loop for name in names for i from 0
                unless (and (listp *assigned*) (member name *assigned*)) collect i))
    (loop
      (let ((kept (loop for name in names for i from 0
                        when (and (member i (gethash self *called-parameters*))
                                  (some (lambda (form) (kept-p name form)) body))
                          collect i)))
        (unless kept (return))
        (setf (gethash self *called-parameters*)
              (set-difference (gethash self *called-parameters*) kept))))))

(defun escaping-continuation (args)
  ;; (call/cc (lambda (k) body ...)) whose K the body only calls.
  (let* ((form (and args (null (cdr args)) (syntax-value (first args))))
         (items (and (consp form) (null (last-tail form)) form))
         (head (and items (syntax-value (first items))))
         (params (and (cddr items) (syntax-value (second items)))))
    (and (name-p head) (equal (symbol-name head) "lambda") (not (lexical-home head))
         (consp params) (null (cdr params)) (name-p (syntax-value (car params)))
         (listp *assigned*) (not (member (syntax-value (car params)) *assigned*))
         (notany (lambda (form) (kept-p (syntax-value (car params)) form)) (cddr items)))))

(defun known-callee (head)
  (and *direct* (name-p head)
       (if (lexical-home head)
           (and *local-procedures* (nth-value 1 (gethash head *local-procedures*)))
           (and *known-procedures* (nth-value 1 (gethash head *known-procedures*))))
       head))

(defun marker-free-p (name)
  (or (and *local-procedures* (gethash name *local-procedures*))
      (and *known-procedures* (gethash name *known-procedures*))))

(defun local-procedure (name params)
  ;; A rest parameter is collected by a wrapper that defers its call.
  (when (and *direct* *local-procedures* (listp *assigned*) (not (member name *assigned*))
             (listp params) (null (last-tail params)))
    (setf (gethash name *local-procedures*) nil)
    (list name nil nil nil)))

(defun note-marker-source ()
  ;; A tail call here returns whatever its callee returns.
  (when (and *open-procedure* (eq *body* (second *open-procedure*)))
    (setf (fourth *open-procedure*) t)))

(defun close-open-procedure ()
  ;; Nothing in the body can return the marker, so neither can a call to
  ;; it. Drop the checks after its calls to itself.
  (destructuring-bind (name body checks may-return-marker) *open-procedure*
    (declare (ignore body))
    (unless may-return-marker
      (when checks
        (setf (evergreen.core::builder-ops *body*)
              (remove-if (lambda (op) (member op checks :test #'eq)) (evergreen.core::builder-ops *body*))))
      (if (and *local-procedures* (nth-value 1 (gethash name *local-procedures*)))
          (setf (gethash name *local-procedures*) t)
          (setf (gethash name *known-procedures*) t)))))

(defun resolve-pending (value)
  ;; VALUE came from a call that may have deferred its own tail call.
  (let ((deferred (gensym)) (done (gensym)))
    (emit :branch-eq value (literal +pending+) deferred)
    (emit :jump done)
    (emit :label deferred)
    (emit :invoke value (literal #'run-pending))
    (emit :label done)))

(defun call-homes (homes next &optional known)
  (cond (next
         ;; The callee may have deferred a call it could not jump to.
         (let ((value (apply #'result :invoke homes)))
           (cond ((and known (marker-free-p known)))
                 ((and known *open-procedure* (eq known (first *open-procedure*))
                       (eq *body* (second *open-procedure*)))
                  ;; Decided when the body is complete.
                  (let ((before (evergreen.core::builder-ops *body*)))
                    (resolve-pending value)
                    (setf (third *open-procedure*)
                          (append (ldiff (evergreen.core::builder-ops *body*) before)
                                  (third *open-procedure*)))))
                 (t (resolve-pending value)))
           (funcall next value)))
        ((> (length homes) 7)
         ;; More than six arguments cannot replace this frame. Return
         ;; the marker to whoever waits for this body's value.
         (note-marker-source)
         (apply #'result :invoke (literal #'defer-call) homes))
        (t (unless (and known (marker-free-p known)) (note-marker-source))
           (apply #'emit :save-invoke nil homes)
           (emit :return-saved)
           :done)))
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
               (let ((form (if (syntax-p node) (syntax-value node) node)))
                 (when (consp form)
                   (let ((op (if (syntax-p (first form)) (syntax-value (first form)) (first form))))
                     (unless (eq op (identifier "quote"))
                       (when (and (eq op (identifier "set!")) (consp (cdr form)))
                         (pushnew (if (syntax-p (second form)) (syntax-value (second form)) (second form))
                                  names))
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

;; A direct build turns a tail call from a procedure to itself into a
;; jump to the top of its own frame. SELF names the unassigned local
;; that holds the procedure being compiled.
(defvar *self* nil)
(defvar *self-name* nil)
(defvar *self-open* nil)

(defun self-call-p (head args next)
  (and *direct* (null next) *self* (eq head (first *self*)) (eq *body* (second *self*))
       (= (length args) (fourth *self*))))

(defun self-jump (args)
  (labels ((collect (rest homes)
             (if rest
                 ;; A value still sitting in a parameter's home moves to
                 ;; a fresh one first, so a swap reads the old values.
                 (expression (car rest)
                   (lambda (home)
                     (collect (cdr rest)
                              (cons (if (< home (fourth *self*)) (result :copy home) home)
                                    homes))))
                 (progn
                   (loop for home in (reverse homes) for i from 0 do (emit :copy i home))
                   (emit :poll)
                   (emit :jump (third *self*))
                   :done))))
    (collect args nil)))

;; The name a definition gives the procedure it is about to compile.
(defvar *definition-name* nil)

;; A procedure with a rest parameter is a fixed body that takes the rest
;; list last, behind an entry that accepts any count at or above the
;; required one. The entry gathers the extra arguments and leaves by a
;; tail call, so the body can still be promoted to T2 at its own entry.
(defun leave (homes)
  ;; End this body with a call, the way the build makes a tail call.
  (finish (if *direct*
              (call-homes homes nil)
              (apply #'result :invoke (literal #'tail-call) homes))))

(defun rest-entry (function required)
  (let ((outer (builder-locals *body*)) (key (list nil)))
    (push (cons key function) (builder-locals *body*))
    (prog1 (closure required
             (lambda ()
               (leave (cons (lexical-home key)
                            (append (loop for i below required collect i)
                                    (list *rest-arguments*)))))
             :rest t)
      (setf (builder-locals *body*) outer))))

;; CASE-LAMBDA expands to a call whose operator is one of these, with a
;; procedure for each clause as the operands.
(defstruct (case-dispatch (:constructor case-dispatch (arities))) arities)

(defun no-case-clause (count)
  (error "no case-lambda clause accepts ~D arguments" count))

(defun case-entry (arities keys)
  ;; ARITIES holds (FIXED . REST-P) for each clause and KEYS names the
  ;; home of its procedure. The first clause that accepts the count
  ;; wins. Each count up to the widest fixed prefix has its own arm,
  ;; which passes on exactly the arguments it was given. A longer call
  ;; can only suit a clause with a rest parameter, and is applied.
  (let ((positional (reduce #'max arities :key #'car :initial-value 0)))
    (flet ((clause (count)
             (loop for (fixed . rest-p) in arities for key in keys
                   when (if rest-p (>= count fixed) (= count fixed)) return key)))
      (closure 0
        (lambda ()
          (let ((count *argument-count*) (rest *rest-arguments*)
                (arms (loop for n to positional collect (gensym))))
            (loop for arm in arms for n from 0 do
              (emit :branch-eq count (literal n) arm))
            (let ((key (clause (1+ positional))))
              (if key
                  (leave (list* (literal #'scheme-apply) (lexical-home key)
                                (append (loop for i below positional collect i) (list rest))))
                  (finish (result :invoke (literal #'no-case-clause) count))))
            (loop for arm in arms for n from 0 for key = (clause n) do
              (emit :label arm)
              (if key
                  (leave (cons (lexical-home key) (loop for i below n collect i)))
                  (finish (result :invoke (literal #'no-case-clause) count))))
            :done))
        :optional positional :rest t))))

(defun case-lambda-form (dispatch forms next)
  (labels ((collect (forms keys)
             (if forms
                 (expression (car forms)
                   (lambda (home)
                     (let ((key (list nil)))
                       (push (cons key home) (builder-locals *body*))
                       (collect (cdr forms) (cons key keys)))))
                 (deliver (case-entry (case-dispatch-arities dispatch) (reverse keys)) next))))
    (collect forms nil)))

(defun procedure (node params body &optional self)
  (unless body (fail node "missing procedure body"))
  (let* ((rest (last-tail params))
         (fixed (loop for tail = params then (cdr tail) while (consp tail) collect (car tail)))
         (all (if rest (append fixed (list rest)) fixed))
         (*core-name* (body-name (let ((name (or self *definition-name*)))
                                   (if name (symbol-name name) "lambda"))
                                 (syntax-location node)))
         (fn (closure (length all)
               (lambda ()
                 (let* ((start (gensym))
                        ;; Procedures nested in this one do not inherit
                        ;; the definition's name.
                        (*definition-name* nil)
                        (names (mapcar #'variable-name all))
                        (*self* (and *direct* self (null rest)
                                     (list self *body* start (length all)))))
                   (when (and *open-procedure* self (eq self (first *open-procedure*))
                              (null (second *open-procedure*)))
                     (setf (second *open-procedure*) *body*)
                     (unless rest (note-called-parameters self fixed body)))
                   (when *self*
                     (emit :label start)
                     ;; Never-assigned parameters hold plain values, so a
                     ;; scalar double loop can run them in registers.
                     (when (and (null (cdr body)) (listp *assigned*)
                                (notany (lambda (name) (member name *assigned*)) names))
                       (let ((plan (double-loop-plan self names (car body))))
                         (when plan
                           (emit :poll)
                           (emit-double-loop plan
                                             (loop for name in names for i from 0
                                                   collect (cons name i))
                                             start)))))
                   (loop for param in all for i from 0 for name in names do
                     (when (assoc name (builder-locals *body*)) (fail param "duplicate parameter"))
                     (bind-home name i))
                   (prog1 (procedure-body body)
                     (when (and *open-procedure* (eq *body* (second *open-procedure*)))
                       (close-open-procedure)))))
               :arguments (when *debugging*
                            (loop for param in all for value = (syntax-value param)
                                  collect (if (name-p value) (symbol-name value) "argument"))))))
    (if rest (rest-entry fn (length fixed)) fn)))

(defun leading-definition-p (body)
  (let ((items (and body (syntax-value (car body)))))
    (and (consp items) (eq (syntax-value (car items)) (identifier "define")))))

(defun direct-let (args next)
  (let ((pairs (mapcar #'proper-items (proper-items (car args)))))
    (labels ((bind (rest homes)
               (cond (rest
                      (unless (= (length (car rest)) 2)
                        (fail (car args) "expected a name and initializer"))
                      (expression (second (car rest))
                                  (lambda (home) (bind (cdr rest) (cons home homes)))))
                     (t
                      (loop for pair in pairs for home in (reverse homes)
                            do (bind-home (variable-name (first pair)) home))
                      (compile-sequence (cdr args) next)))))
      (bind pairs nil))))

(defun values-binding (args)
  ;; (call-with-values (lambda () (values e ...)) (lambda (x ...) body ...))
  ;; binds each X to its E, as LET-VALUES and RECEIVE expand to. Answer
  ;; the names, the expressions and the body, or NIL for any other shape.
  (flet ((lambda-parts (node)
           (let ((items (and (consp (syntax-value node)) (null (last-tail (syntax-value node)))
                             (proper-items node))))
             (when (and (cddr items)
                        (let ((head (syntax-value (first items))))
                          (and (name-p head) (equal (symbol-name head) "lambda")
                               (not (lexical-home head)))))
               (let ((params (syntax-value (second items))))
                 (when (and (listp params) (null (last-tail params)))
                   (cons params (cddr items))))))))
    (let ((producer (lambda-parts (first args))) (consumer (lambda-parts (second args))))
      (when (and producer consumer (null (car producer)) (null (cddr producer))
                 (not (leading-definition-p (cdr consumer))))
        (let* ((form (second producer))
               (items (and (consp (syntax-value form)) (null (last-tail (syntax-value form)))
                           (proper-items form)))
               (head (and items (syntax-value (first items)))))
          (when (and (name-p head) (equal (symbol-name head) "values")
                     (not (lexical-home head)) (standard-procedure head)
                     (= (length (rest items)) (length (car consumer))))
            (list (car consumer) (rest items) (cdr consumer))))))))

(defun direct-bind (names initializers body next)
  (labels ((bind (rest homes)
             (cond (rest
                    (expression (car rest) (lambda (home) (bind (cdr rest) (cons home homes)))))
                   (t
                    (loop for name in names for home in (reverse homes)
                          do (bind-home (variable-name name) home))
                    (compile-sequence body next)))))
    (bind initializers nil)))

(defun parallel-let (node args next)
  (unless args (fail node "missing bindings"))
  (when (and *direct* (cdr args) (not (leading-definition-p (cdr args))))
    (return-from parallel-let (direct-let args next)))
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
  (when *direct*
    (return-from branch
      (let ((otherwise (gensym)))
        (emit :branch-eq test (literal +false+) otherwise)
        (cond (next
               (let ((dst (home)) (done (gensym)))
                 (let ((*arm-value* t))
                   (emit :copy dst (funcall yes))
                   (emit :jump done)
                   (emit :label otherwise)
                   (emit :copy dst (funcall no)))
                 (emit :label done)
                 (funcall next dst)))
              (t
               (let ((*arm-value* nil))
                 (finish (funcall yes))
                 (emit :label otherwise)
                 (finish (funcall no))))))))
  (save-next next)
  (let ((dst (home)) (otherwise (gensym)) (done (gensym)))
    (emit :branch-eq test (literal +false+) otherwise)
    (emit :copy dst (funcall yes))
    (emit :jump done)
    (emit :label otherwise)
    (emit :copy dst (funcall no))
    (emit :label done)
    dst))

;; Homes known to hold a fixnum literal need no tag test. Home numbers
;; are private to a body, so remember the body with each one.
(defvar *fixnum-homes* nil)

(defun fixnum-home-p (home)
  (loop for (body . known) in *fixnum-homes*
        thereis (and (eq body *body*) (eql known home))))

(defun fixnum-guard (home slow)
  (unless (fixnum-home-p home)
    (emit :branch-nil (result :fixnum-test home (literal t) most-negative-fixnum
                              most-positive-fixnum)
          slow)))

(defun jump-unless-false (value target)
  (let ((skip (gensym)))
    (emit :branch-eq value (literal +false+) skip)
    (emit :jump target)
    (emit :label skip)))

(defun order-branch (op handler x y negate otherwise)
  ;; One generic comparison gives the order of two reals: -1, 0 or 1, and
  ;; 1 for an unordered pair, so every predicate on a NaN is false. The
  ;; code generators keep fixnums and doubles in line, T1 records what
  ;; it sees and T2 specialises. HANDLER reports operands that are not
  ;; real numbers.
  (let* ((swap (member op '(">" ">=") :test #'equal))
         (order (result :ieee-compare (if swap y x) (if swap x y) (failure-slot handler))))
    (cond ((equal op "=")
           (if negate
               (emit :branch-eq order (literal 0) otherwise)
               (let ((same (gensym)))
                 (emit :branch-eq order (literal 0) same)
                 (emit :jump otherwise)
                 (emit :label same))))
          (t
           ;; < and > hold for an order below 0, <= and >= below 1.
           (let ((bound (literal (if (member op '("<" ">") :test #'equal) 0 1))))
             (emit (if negate :exit-lt :exit-ge) order bound otherwise))))))

(defun compare-branch (op library x y negate otherwise &optional handler)
  ;; Jump to OTHERWISE when the comparison is false, or true if NEGATE.
  ;; LIBRARY emits the library call for operands that are not both fixnums.
  (let ((slow (gensym)) (join (gensym)))
    (fixnum-guard x slow)
    (fixnum-guard y slow)
    (cond ((equal op "=")
           (if negate
               (emit :branch-eq x y otherwise)
               (let ((same (gensym)))
                 (emit :branch-eq x y same)
                 (emit :jump otherwise)
                 (emit :label same))))
          (t
           (destructuring-bind (kind a b)
               (cond ((equal op "<") (if negate (list :exit-lt x y) (list :exit-ge x y)))
                     ((equal op ">") (if negate (list :exit-lt y x) (list :exit-ge y x)))
                     ((equal op "<=") (if negate (list :exit-ge y x) (list :exit-lt y x)))
                     (t (if negate (list :exit-ge x y) (list :exit-lt x y))))
             (emit kind a b otherwise))))
    (emit :jump join)
    (emit :label slow)
    ;; Two fixnums compared and branched in one step above. Every other
    ;; pair takes the generic comparison, which keeps doubles in line.
    ;; A value that is first an order and then tested costs more than
    ;; that step for fixnums, so they do not go this way yet (eg2-nr9j).
    (when (and handler (eq egcl.abi::*machine-target* :x64))
      (order-branch op handler x y negate otherwise)
      (emit :label join)
      (return-from compare-branch nil))
    ;; Two finite doubles compare inline. Anything else asks the library.
    (let ((value (if (or (fixnum-home-p x) (fixnum-home-p y))
                     ;; A fixnum literal is never a double.
                     (funcall library)
                     (guarded-double-operation x y t
                       (lambda () (loop-predicate op (result :real-compare x y) (literal 0)))
                       library))))
      (if negate
          (jump-unless-false value otherwise)
          (emit :branch-eq value (literal +false+) otherwise)))
    (emit :label join)))

(defun constant-choices (node)
  ;; The elements of a quoted list that all compare by identity, or NIL.
  (let ((form (syntax-value node)))
    ;; A macro template spells QUOTE with a private symbol of that name.
    (when (and (consp form) (= 2 (length form))
               (let ((head (syntax-value (first form))))
                 (and (name-p head) (equal (symbol-name head) "quote")
                      (not (lexical-home head)))))
      (let ((items (datum (second form))))
        (and (consp items) (null (last-tail items)) (<= (length items) 256)
             (every (lambda (item)
                      (or (symbolp item) (characterp item) (typep item 'fixnum)))
                    items)
             items)))))

(defun choice-ranges (x choices found missing)
  ;; Many characters: sort their codes into runs and test each run with
  ;; two comparisons. A code below a run is below every later one too.
  (let* ((codes (sort (remove-duplicates (mapcar #'char-code choices)) #'<))
         (runs (loop with start = (first codes) with end = (first codes)
                     for code in (rest codes)
                     if (= code (1+ end)) do (setf end code)
                     else collect (cons start end) into done
                          and do (setf start code end code)
                     finally (return (append done (list (cons start end)))))))
    (emit :branch-nil (result :tag-test x (literal t) :character) missing)
    (let ((code (result :char-code x)))
      (loop for (low . high) in runs do
        (emit :exit-lt code (literal low) missing)
        (emit :exit-lt code (literal (1+ high)) found))
      (emit :jump missing))))

(defun test-jump (node negate target)
  (test-form node negate (lambda (emit-branch) (funcall emit-branch target) nil)))

(defun test-each (args negate otherwise and-p)
  ;; Jump to OTHERWISE when the AND or OR of ARGS is false, or true if
  ;; NEGATE. Each operand is evaluated only if the ones before it did not
  ;; decide the outcome.
  (if (null args)
      (when (if negate and-p (not and-p)) (emit :jump otherwise))
      (let ((pass (gensym)) (passed nil))
        (loop for (arg . more) on args do
          (cond ((eq and-p (not negate))
                 ;; AND fails, or a negated OR succeeds, on any operand.
                 (test-jump arg (not and-p) otherwise))
                ;; Otherwise an earlier operand can settle it the other
                ;; way, and only the last one can reach OTHERWISE.
                (more (test-jump arg (not and-p) pass) (setf passed t))
                (t (test-jump arg and-p otherwise))))
        (when passed (emit :label pass)))))

(defun test-form (node negate k)
  ;; K receives a function that emits the jump taken when the test fails.
  (let* ((form (syntax-value node))
         (head (and (consp form) (syntax-value (first form))))
         (op (and (name-p head) (not (lexical-home head)) (symbol-name head)))
         (standard (and op (standard-procedure head)))
         (args (and (consp form) (cdr form))))
    (flet ((unary (emitter)
             (expression (first args)
               (lambda (x) (funcall k (lambda (otherwise) (funcall emitter x otherwise))))))
           (binary (emitter)
             (expression (first args)
               (lambda (x)
                 (expression (second args)
                   (lambda (y) (funcall k (lambda (otherwise) (funcall emitter x y otherwise)))))))))
      (cond ((and standard (equal op "not") (= 1 (length args)))
             (test-form (first args) (not negate) k))
            ((and *direct* (member op '("and" "or") :test #'equal) (listp args)
                  (null (last-tail args)))
             ;; Only the outcome matters here, so each operand branches
             ;; without its value ever becoming a boolean.
             (funcall k (lambda (otherwise)
                          (test-each args negate otherwise (equal op "and")))))
            ((and standard (= 2 (length args)) (standard-binary head op)
                  (member op '("=" "<" ">" "<=" ">=") :test #'equal))
             (binary (lambda (x y otherwise)
                       (compare-branch op (lambda () (result :invoke (literal standard) x y))
                                       x y negate otherwise
                                       (lambda (a b)
                                         ;; > and >= compare in the other order.
                                         (if (member op '(">" ">=") :test #'equal)
                                             (funcall standard b a)
                                             (funcall standard a b))
                                         (error "~A: expected real numbers" op))))))
            ((and standard (= 1 (length args))
                  (member op '("zero?" "positive?" "negative?") :test #'equal))
             ;; Compare with a literal zero. Other numbers ask the library.
             (unary (lambda (x otherwise)
                      (let ((zero (literal 0)))
                        (push (cons *body* zero) *fixnum-homes*)
                        (compare-branch (cond ((equal op "zero?") "=")
                                              ((equal op "positive?") ">")
                                              (t "<"))
                                        (lambda () (result :invoke (literal standard) x))
                                        x zero negate otherwise
                                        (lambda (a b)
                                          (funcall standard (if (equal op "positive?") b a))
                                          (error "~A: expected a real number" op)))))))
            ((and standard (equal op "eq?") (= 2 (length args)))
             (binary (lambda (x y otherwise)
                       (if negate
                           (emit :branch-eq x y otherwise)
                           (let ((same (gensym)))
                             (emit :branch-eq x y same)
                             (emit :jump otherwise)
                             (emit :label same))))))
            ((and standard (member op '("memv" "memq") :test #'equal) (= 2 (length args))
                  (constant-choices (second args)))
             ;; CASE tests membership in a constant list. Symbols, fixnums,
             ;; characters, booleans and the empty list compare by identity.
             (let ((choices (constant-choices (second args))))
               (unary (lambda (x otherwise)
                        (let ((found (gensym)) (missing (gensym)))
                          (if (and (cddddr choices) (every #'characterp choices))
                              (choice-ranges x choices found missing)
                              (progn
                                (dolist (choice choices) (emit :branch-eq x (literal choice) found))
                                (emit :jump missing)))
                          ;; FOUND and MISSING lead to the two outcomes.
                          (emit :label found)
                          (when negate (emit :jump otherwise))
                          (let ((done (gensym)))
                            (emit :jump done)
                            (emit :label missing)
                            (unless negate (emit :jump otherwise))
                            (emit :label done)))))))
            ((and standard (member op '("eqv?" "char=?") :test #'equal) (= 2 (length args)))
             ;; Identical operands are equal: for CHAR=? only if they are
             ;; characters. Any other pair asks the library, which also
             ;; reports a wrong type.
             (binary (lambda (x y otherwise)
                       (let ((same (gensym)) (done (gensym)) (ask (gensym)))
                         ;; CHAR=? must still reject two identical operands
                         ;; that are not characters.
                         (when (equal op "char=?")
                           (emit :branch-nil (result :tag-test x (literal t) :character) ask))
                         (emit :branch-eq x y same)
                         (emit :label ask)
                         (let ((value (result :invoke (literal standard) x y)))
                           (if negate
                               (jump-unless-false value otherwise)
                               (emit :branch-eq value (literal +false+) otherwise)))
                         (emit :jump done)
                         (emit :label same)
                         (when negate (emit :jump otherwise))
                         (emit :label done)))))
            ((and standard (equal op "null?") (= 1 (length args)))
             (unary (lambda (x otherwise)
                      (if negate
                          (emit :branch-nil x otherwise)
                          (let ((empty (gensym)))
                            (emit :branch-nil x empty)
                            (emit :jump otherwise)
                            (emit :label empty))))))
            ((and standard (equal op "pair?") (= 1 (length args)))
             (unary (lambda (x otherwise)
                      (let ((pair (result :tag-test x (literal t) :cons)))
                        (if negate
                            (let ((atom (gensym)))
                              (emit :branch-nil pair atom)
                              (emit :jump otherwise)
                              (emit :label atom))
                            (emit :branch-nil pair otherwise))))))
            (t
             (expression node
               (lambda (value)
                 (funcall k (lambda (otherwise)
                              (if negate
                                  (jump-unless-false value otherwise)
                                  (emit :branch-eq value (literal +false+) otherwise)))))))))))

;; A named LET whose name is only called in tail position of its own
;; body is a loop in the enclosing frame: its variables are homes, and a
;; call to the name assigns them and jumps. Nothing is allocated. Each
;; entry is (name label homes body).
(defvar *loops* nil)

(defun keyword-form-p (node name)
  (let* ((form (syntax-value node)) (head (and (consp form) (syntax-value (first form)))))
    (and (name-p head) (equal (symbol-name head) name) (not (lexical-home head)))))

(defun loop-tail-p (name count node)
  ;; Whether NAME occurs in NODE only as a call with COUNT operands in
  ;; tail position. Every form this does not take apart must not
  ;; mention NAME at all.
  (let ((form (syntax-value node)))
    (flet ((quiet (nodes) (notany (lambda (item) (mentions-p name item)) nodes))
           (body (nodes)
             (and nodes (notany (lambda (item) (mentions-p name item)) (butlast nodes))
                  (loop-tail-p name count (car (last nodes))))))
      (cond ((atom form) (not (eq form name)))
            ((last-tail form) (not (mentions-p name node)))
            ((eq (syntax-value (first form)) name)
             (and (= (length (rest form)) count) (quiet (rest form))))
            ((keyword-form-p node "quote") t)
            ((keyword-form-p node "if")
             (and (<= 2 (length (rest form)) 3) (quiet (list (second form)))
                  (every (lambda (arm) (loop-tail-p name count arm)) (cddr form))))
            ((or (keyword-form-p node "begin") (keyword-form-p node "and")) (body (rest form)))
            ((or (keyword-form-p node "let") (keyword-form-p node "let*"))
             (and (cddr form) (quiet (list (second form)))
                  (not (leading-definition-p (cddr form))) (body (cddr form))))
            ((keyword-form-p node "cond")
             (every (lambda (clause)
                      (let ((items (syntax-value clause)))
                        (and (consp items) (null (last-tail items))
                             (if (some (lambda (item) (eq (syntax-value item) (identifier "=>"))) items)
                                 (quiet items)
                                 (and (or (eq (syntax-value (first items)) (identifier "else"))
                                          (quiet (list (first items))))
                                      (or (null (rest items)) (body (rest items))))))))
                    (rest form)))
            (t (not (mentions-p name node)))))))

(defun named-loop (items)
  ;; ((letrec ((name (lambda (x ...) body ...))) name) init ...), which
  ;; is what a named LET expands to. Answer (name params body) when it
  ;; can be a loop in this frame.
  (let* ((head (first items)) (form (syntax-value head)))
    (when (and *direct* (keyword-form-p head "letrec") (= 3 (length form)))
      (let* ((bindings (syntax-value (second form)))
             (binding (and (consp bindings) (null (cdr bindings)) (syntax-value (car bindings))))
             (name (and (consp binding) (= 2 (length binding)) (syntax-value (first binding))))
             (fn (and name (second binding))))
        (when (and (name-p name) (eq (syntax-value (third form)) name)
                   (keyword-form-p fn "lambda") (cddr (syntax-value fn))
                   (listp *assigned*) (not (member name *assigned*)))
          (let* ((params (syntax-value (second (syntax-value fn))))
                 (body (cddr (syntax-value fn))))
            (when (and (listp params) (null (last-tail params))
                       (every (lambda (param) (name-p (syntax-value param))) params)
                       (= (length params) (length (rest items)))
                       (not (leading-definition-p body))
                       ;; A loop over doubles that can run in registers
                       ;; stays a procedure, which compiles it that way.
                       (not (and (null (cdr body))
                                 (notany (lambda (param)
                                           (member (syntax-value param) *assigned*))
                                         params)
                                 (double-loop-plan name (mapcar #'syntax-value params)
                                                   (car body))))
                       (notany (lambda (form) (mentions-p name form)) (butlast body))
                       (loop-tail-p name (length params) (car (last body))))
              (list name params body))))))))

(defun direct-loop (name params body initializers next)
  (labels ((bind (rest homes)
             (if rest
                 ;; Each variable gets a home of its own, which a jump
                 ;; back assigns.
                 (expression (car rest)
                   (lambda (home) (bind (cdr rest) (cons (result :copy home) homes))))
                 (let ((homes (reverse homes)) (start (gensym)))
                   (emit :label start)
                   ;; An assigned variable gets a new cell on every trip.
                   (loop for param in params for home in homes
                         do (bind-home (variable-name param) home))
                   (let ((*loops* (cons (list name start homes *body*) *loops*)))
                     (compile-sequence body next))))))
    (bind initializers nil)))

(defun loop-jump (entry args)
  (destructuring-bind (name start homes body) entry
    (declare (ignore name body))
    (labels ((collect (rest values)
               (if rest
                   ;; A value still in a loop variable's home moves to a
                   ;; fresh one first, so a swap reads the old values.
                   (expression (car rest)
                     (lambda (home)
                       (collect (cdr rest)
                                (cons (if (member home homes) (result :copy home) home) values))))
                   (progn
                     (loop for home in homes for value in (reverse values)
                           do (emit :copy home value))
                     (emit :poll)
                     (emit :jump start)
                     :done))))
      (collect args nil))))

(defun direct-arms (emit-branch next yes no)
  (let ((otherwise (gensym)))
    (funcall emit-branch otherwise)
    (cond (next
           (let ((dst (home)) (done (gensym)))
             ;; An arm that ends in a loop jump has no value to deliver.
             (flet ((arm (value) (unless (eq value :done) (emit :copy dst value))))
               (let ((*arm-value* t))
                 (arm (funcall yes))
                 (emit :jump done)
                 (emit :label otherwise)
                 (arm (funcall no))))
             (emit :label done)
             (funcall next dst)))
          (t
           (let ((*arm-value* nil))
             (finish (funcall yes))
             (emit :label otherwise)
             (finish (funcall no)))))))

(defun direct-arithmetic (node items x y)
  ;; Fixnum operands stay inline. Everything else calls the library procedure.
  (let* ((head (syntax-value (first items))) (op (symbol-name head))
         (fn (standard-binary head op))
         (kind (cond ((equal op "+") :add) ((equal op "-") :sub)
                     ((equal op "*") :rational-product)
                     ((equal op "/") :rational-divide))))
    (if kind
        ;; A plain generic operation. The code generators keep fixnums
        ;; and doubles in line, T1 records what it sees and T2
        ;; specialises. Operands that are not numbers go to the library
        ;; procedure for its error.
        (flet ((plain ()
                 (result kind x y
                         (failure-slot (lambda (x y)
                                         (funcall fn x y)
                                         (error "~A: expected numbers" op))))))
          (if (eq kind :rational-divide)
              ;; An exact zero divisor is an error whatever the dividend.
              ;; The generic divide would answer an infinity for a double.
              (let ((zero (gensym)) (done (gensym)) (dst (home)))
                (emit :branch-eq y (literal 0) zero)
                (emit :copy dst (plain))
                (emit :jump done)
                (emit :label zero)
                (emit :invoke dst (literal fn) x y)
                (emit :label done)
                dst)
              (plain)))
        (if (and (eq egcl.abi::*machine-target* :x64)
                 (member op '("<" ">" "<=" ">=") :test #'equal))
            ;; As a value: two fixnums compare at once, and any other
            ;; pair takes the shared generic comparison.
            (guarded-fixnum-operation x y
              (lambda () (loop-predicate op x y))
              (lambda ()
                (ordered-test op x y
                              (lambda (a b)
                                (if (member op '(">" ">=") :test #'equal)
                                    (funcall fn b a)
                                    (funcall fn a b))
                                (error "~A: expected real numbers" op))
                              (literal +true+) (literal +false+))))
            (loop-numeric-result node items x y)))))

(defun direct-division (kind fn x y)
  ;; The inline divide needs a fixnum dividend and a positive fixnum
  ;; divisor. Zero, negative and other divisors ask the library.
  (let ((slow (gensym)) (join (gensym)) (dst (home)))
    (fixnum-guard x slow)
    (fixnum-guard y slow)
    (emit :exit-ge (literal 0) y slow)
    (emit :fixnum-divide dst x y kind)
    (emit :jump join)
    (emit :label slow)
    (emit :invoke dst (literal fn) x y)
    (emit :label join)
    dst))

(defun conditional (node args next)
  (unless (<= 2 (length args) 3) (fail node "expected two or three operands for if"))
  (when *direct*
    (return-from conditional
      (test-form (first args) nil
        (lambda (emit-branch)
          (direct-arms emit-branch next
            (lambda () (expression (second args) (arm-next)))
            (lambda () (if (third args) (expression (third args) (arm-next))
                           (literal +unspecified+))))))))
  (expression (first args)
    (lambda (test)
      (branch test next
              (lambda () (expression (second args) (arm-next)))
              (lambda () (if (third args) (expression (third args) (arm-next)) (literal +unspecified+)))))))

(defun short-circuit (args next and-p)
  (cond ((null args) (deliver (literal (if and-p +true+ +false+)) next))
        ((null (cdr args)) (expression (first args) next))
        ((and *direct* and-p)
         ;; An operand that fails is #f, so the answer then is #f too.
         (test-form (first args) nil
           (lambda (emit-branch)
             (direct-arms emit-branch next
               (lambda () (short-circuit (rest args) (arm-next) t))
               (lambda () (literal +false+))))))
        (t
         (expression (first args)
           (lambda (test)
             (let ((keep (lambda () test))
                   (more (lambda () (short-circuit (rest args) (arm-next) and-p))))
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
          ((and *direct* (cdr clause)
                (not (eq (syntax-value (second clause)) (identifier "=>"))))
           (test-form (car clause) nil
             (lambda (emit-branch)
               (direct-arms emit-branch next
                 (lambda () (compile-sequence (cdr clause) (arm-next)))
                 (lambda () (clauses (cdr args) (arm-next) fallback))))))
          (t
           (expression (car clause)
             (lambda (test)
               (branch test next
                       (lambda ()
                         (cond ((null (cdr clause)) test)
                               ((and *direct* (eq (syntax-value (second clause)) (identifier "=>"))
                                     (not (lexical-home (identifier "=>"))))
                                (let ((k (arm-next)))
                                  (expression (third clause)
                                    (lambda (receiver) (call-homes (list receiver test) k)))))
                               ((and (eq (syntax-value (second clause)) (identifier "=>"))
                                     (not (lexical-home (identifier "=>"))))
                                (unless (= (length clause) 3) (fail (car args) "invalid => clause"))
                                (let ((key (gensym)))
                                  (push (cons key test) (builder-locals *body*))
                                  (expression (third clause)
                                    (lambda (receiver)
                                      (result :invoke (literal #'tail-call)
                                              receiver (lexical-home key))))))
                               (t (compile-sequence (cdr clause) (arm-next)))))
                       (lambda () (clauses (cdr args) (arm-next) fallback)))))))))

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
    (when *direct*
      (return-from guard-form
        (call-homes (list (literal #'scheme-guard) handler body) next)))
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
           (store (let ((*definition-name* name))
                    (or (and (not *direct*) (or global (not (member name *assigned-locals*)))
                             (closed-definition node name (cdr signature) (cdr args) global))
                        (let ((*open-procedure*
                                (if global
                                    (and (known-callee name) (list name nil nil nil))
                                    (local-procedure name (cdr signature)))))
                          (procedure node (cdr signature) (cdr args)
                                     (if global
                                         (and *open-procedure* name)
                                         (and (listp *assigned*)
                                              (not (member name *assigned*)) name))))))))
          (t (let* ((init (syntax-value (second args)))
                    (head (and (consp init) (syntax-value (first init))))
                    ;; The lambda case consumes the name before it compiles
                    ;; anything else, so no later procedure can see it.
                    ;; Likewise consumed by the lambda. The rest of the
                    ;; enclosing body is compiled inside this binding.
                    (*self-open*
                      (and (eq head (identifier "lambda")) (not (lexical-home head))
                           (if global
                               (and (known-callee name) (list name nil nil nil))
                               (and (consp (cdr init))
                                    (local-procedure name (syntax-value (second init)))))))
                    (*self-name* (and (if global
                                          *self-open*
                                          (and (listp *assigned*)
                                               (not (member name *assigned*))))
                                      (eq head (identifier "lambda"))
                                      (not (lexical-home head))
                                      name)))
               (expression (second args) #'store))))))))

(defvar *standard-definitions* nil)
(defvar *imported-bindings* nil)

;; A program with no import runs in the interactive prelude, where the
;; standard procedures are ordinary globals that can be redefined. A
;; closed loop runs nothing that could redefine one, so it may assume
;; each still holds its standard procedure if it checks that once on
;; entry. While *SPECULATING*, STANDARD-PROCEDURE answers for such a
;; global and records the cell and the procedure it must still hold.
(defvar *speculating* nil)
(defvar *speculations* nil)

;; Each prelude cell and the procedure it was created with.
(defvar *prelude-standard* nil)

(defun speculated-procedure (name)
  (let* ((binding (gethash name *globals*))
         (original (and binding *prelude-standard* (gethash binding *prelude-standard*))))
    (when (and original (eq (car binding) original))
      (pushnew (cons binding original) *speculations* :key #'car)
      original)))

(defun untouched-procedure (name)
  ;; A program read whole before it runs cannot change a prelude
  ;; procedure it never defines or assigns, so the cell still holds the
  ;; procedure it was created with for as long as the program runs.
  (when (and *direct* *untouched-names* (funcall *untouched-names* name))
    (let* ((binding (gethash name *globals*))
           (original (and binding *prelude-standard* (gethash binding *prelude-standard*))))
      (and original (eq (car binding) original) original))))

(defun standard-procedure (name)
  ;; Match the immutable library cell, not just its spelling. In particular,
  ;; an import can rename subtraction to +, or the REPL can redefine +.
  (cond ((and *direct* *standard-definitions* (symbolp name) (null (symbol-package name)))
         ;; A macro template refers to the library through a private
         ;; symbol that holds the cell. The program cannot rebind it.
         (let ((binding (get name 'library-cell))
               (private (gethash (identifier (symbol-name name)) *standard-definitions*)))
           (when (and binding private (eq binding (get private 'library-cell)))
             (car binding))))
        ((and *imported-bindings* *standard-definitions*)
         (let ((binding (gethash name *imported-bindings*))
               (private (gethash name *standard-definitions*)))
           (cond ((and binding private (eq binding (gethash name *globals*))
                       (eq binding (get private 'library-cell)))
                  (car binding))
                 ((and *speculating* (not binding)) (speculated-procedure name))
                 (t (untouched-procedure name)))))
        (*speculating* (speculated-procedure name))
        (t (untouched-procedure name))))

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

(defun application (forms next &key ready add-location earlier direct known)
  ;; A later operand may capture the current continuation. Bind each
  ;; computed operand to a private name so the ordinary closure machinery
  ;; can carry the value across that call without re-evaluating it.
  (flet ((group (fn)
           (apply #'result :invoke (literal fn)
                  (if earlier (lexical-home earlier) (literal nil))
                  (mapcar #'lexical-home (reverse ready)))))
    (cond ((and forms *direct* (>= (length ready) *argument-group-size*))
           ;; A wide call collects its operands in immutable groups, as the
           ;; trampoline does, and is then applied like any deferred call.
           (let ((key (gensym)))
             (push (cons key (group #'argument-group)) (builder-locals *body*))
             (application forms next :earlier key)))
          ((and forms (>= (length ready) *argument-group-size*))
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
                              :add-location add-location :earlier earlier :direct direct
                              :known known)))))
          (direct
           ;; Operands may have suspended. The callee itself cannot suspend
           ;; or return a transfer, so its answer is available immediately.
           (unless next (note-marker-source))
           (deliver (apply #'result :invoke (mapcar #'lexical-home (reverse ready))) next))
          ((and *direct* earlier)
           (let ((value (group #'grouped-call)))
             (cond (next (resolve-pending value) (funcall next value))
                   (t (note-marker-source) value))))
          ((and *direct* add-location)
           ;; An addition through a + that may have been redefined. While it
           ;; is still the library's, two numbers add in line and anything
           ;; else is reported at this expression. Otherwise make the call,
           ;; as a tail call where this is one.
           (destructuring-bind (fn x y) (mapcar #'lexical-home (reverse ready))
             (let ((other (gensym)) (done (gensym)) (dst (home)))
               (emit :branch-nil (result :invoke (literal #'evergreen.core::builtin-add-p)
                                         fn x y (literal add-location))
                     other)
               (emit :add dst x y)
               (emit :jump done)
               (emit :label other)
               (let ((value (call-homes (list fn x y) (and next #'identity) known)))
                 (unless (eq value :done) (emit :copy dst value)))
               (emit :label done)
               (deliver dst next))))
          (*direct* (call-homes (mapcar #'lexical-home (reverse ready)) next known))
          (t
           (save-next next)
           (if earlier
               (group #'grouped-call)
               (let ((homes (mapcar #'lexical-home (reverse ready))))
                 (flet ((call () (apply #'result :invoke (literal #'tail-call) homes)))
                   (if add-location (binary-add homes add-location #'call) (call)))))))))

(defun expression (node next)
  ;; The rest of the program is compiled inside NEXT, so a position
  ;; lasts until the next expression names its own.
  (let ((value (syntax-value node))
        (*source-position* (or (and *debugging* (syntax-location node)) *source-position*)))
    (cond ((name-p value) (deliver (variable-value node) next))
          ((null value) (fail node "empty application"))
          ((datum-label-p value) (fail node "label reference outside a datum"))
          ((simple-vector-p value) (deliver (literal (datum node)) next))
          ((atom value)
           (let ((home (literal value)))
             (when (and *direct* (typep value 'fixnum))
               (push (cons *body* home) *fixnum-homes*))
             (deliver home next)))
          (t
           (let* ((items (proper-items node)) (args (rest items))
                  (head (syntax-value (first items)))
                  (op (and (name-p head) (not (lexical-home head)) (symbol-name head)))
                  (binary (and op (= 2 (length args)) (standard-binary head op)))
                  (path (and op (loop-pair-op items))))
             (cond
               ((case-dispatch-p head) (case-lambda-form head args next))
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
                  ;; Only the initializer itself is the named procedure.
                  (let ((self *self-name*) (open *self-open*)
                        (*self-name* nil) (*self-open* nil))
                    (deliver (let ((*open-procedure* (or open *open-procedure*)))
                               (procedure node (if (name-p params) formals params) (rest args)
                                          self))
                             next))))
               ((equal op "define") (define-binding node args next))
               ((equal op "set!")
                (unless (= 2 (length args)) (fail node "set! takes two operands"))
                (expression (second args)
                  (lambda (value)
                    (emit :cell-store (cell (first args)) value)
                    (deliver (literal +unspecified+) next))))
               ((and binary *direct*)
                (direct-binary args next
                  (lambda (x y) (direct-arithmetic node items x y))))
               ((and *direct* (equal op "list") args (<= (length args) 8) (standard-procedure head))
                ;; Evaluate left to right, then build the list from its tail.
                (labels ((collect (rest homes)
                           (if rest
                               (expression (car rest)
                                 (lambda (home) (collect (cdr rest) (cons home homes))))
                               (let ((tail (literal nil)))
                                 (dolist (home homes) (setf tail (result :cons home tail)))
                                 (deliver tail next)))))
                  (collect args nil)))
               ;; Only the x86-64 emitter has inline fixnum division. Elsewhere
               ;; these stay calls to the library procedure.
               ((and *direct* (= 2 (length args)) (standard-procedure head)
                     (eq egcl.abi::*machine-target* :x64)
                     (assoc op '(("quotient" . :truncate) ("remainder" . :rem) ("modulo" . :mod)
                                 ("truncate-quotient" . :truncate) ("truncate-remainder" . :rem)
                                 ("floor-remainder" . :mod))
                            :test #'equal))
                (let ((kind (cdr (assoc op '(("quotient" . :truncate) ("remainder" . :rem)
                                             ("modulo" . :mod) ("truncate-quotient" . :truncate)
                                             ("truncate-remainder" . :rem) ("floor-remainder" . :mod))
                                        :test #'equal)))
                      (fn (standard-procedure head)))
                  (direct-binary args next (lambda (x y) (direct-division kind fn x y)))))
               ((and *direct* (equal op "eq?") (= 2 (length args)) (standard-procedure head))
                (direct-binary args next (lambda (x y) (loop-predicate "=" x y))))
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
               ((and *direct* (member op '("call/cc" "call-with-current-continuation")
                                      :test #'equal)
                     (standard-procedure head) (escaping-continuation args))
                ;; The continuation cannot outlive this call, so no frame
                ;; needs copying for it.
                (expression (first args)
                  (lambda (procedure)
                    (call-homes (list (literal #'direct-call/ec) procedure) next))))
               ((and *direct* (equal op "vector") args (<= (length args) 8) (standard-procedure head))
                (labels ((collect (rest homes)
                           (if rest
                               (expression (car rest)
                                 (lambda (home) (collect (cdr rest) (cons home homes))))
                               (progn
                                 (emit :poll)
                                 (deliver (apply #'result :vector-call :elements (reverse homes))
                                          next)))))
                  (collect args nil)))
               ((and *direct* (equal op "call-with-values") (= 2 (length args))
                     (standard-procedure head) (values-binding args))
                (destructuring-bind (names initializers body) (values-binding args)
                  (direct-bind names initializers body next)))
               ((and *direct* (equal op "string-ref") (= 2 (length args)) (standard-procedure head))
                ;; The checked character read reports a bad string or index.
                (direct-binary args next (lambda (x y) (result :char x y))))
               ((and *direct* op (loop-vector-op items))
                ;; The checked vector operations report a bad vector or
                ;; index themselves.
                (let ((vector-op (loop-vector-op items)))
                  (labels ((collect (rest homes)
                             (if rest
                                 (expression (car rest)
                                   (lambda (home) (collect (cdr rest) (cons home homes))))
                                 (let ((value (apply #'result vector-op (reverse homes))))
                                   (deliver (if (eq vector-op :svstore)
                                                (literal +unspecified+)
                                                value)
                                            next)))))
                    (collect args nil))))
               ((direct-local-p head args) (application items next :direct t))
               ((and (name-p head) (assoc head *loops*)
                     (eq *body* (fourth (assoc head *loops*))))
                (loop-jump (assoc head *loops*) args))
               ((and (consp head) (named-loop items))
                (destructuring-bind (name params body) (named-loop items)
                  (direct-loop name params body args next)))
               ((self-call-p head args next) (self-jump args))
               ((and (consp head) (not *direct*) (closed-loop head args next (first items))))
               (t (application items next :known (known-callee head) :add-location
                               (when (and (equal op "+") (= (length args) 2))
                                 (syntax-location node))))))))))

(defvar *building-program* nil)
(defvar *program-forms* nil)

(defun run-compiled-form (entry)
  (let ((*continuation* nil) (*winds* nil) (*handlers* nil)
        (*base-limit* nil) (*base-depth* 0) (*live-konts* nil))
    (if *direct* (finish-direct entry) (finish-call (funcall entry)))))

(defun execute-form (node)
  (let* ((*core-name* (body-name "top-level" (syntax-location node)))
         (*assigned* (if *direct* (assigned-locals (list node)) :unknown))
         (*unboxed* nil) (*fixnum-homes* nil)
         (*local-procedures* (and *direct* (make-hash-table :test 'eq)))
         ;; Let a hot in-frame loop enter T2 in the middle of a call.
         (egcl.xc::*helper-osr* (if *direct* (eq *tier* :auto) egcl.xc::*helper-osr*))
         (*pack-homes* *direct*)
         (entry (compile-body 0 (lambda () (expression node nil)))))
    ;; The same path handles library initializers and program forms.
    ;; Save their compiled closures in dependency order without running
    ;; the user's code, even for libraries imported through other libraries.
    (if *building-program*
        (progn (push (cons (syntax-location node) entry) *program-forms*) +unspecified+)
        (run-compiled-form entry))))
