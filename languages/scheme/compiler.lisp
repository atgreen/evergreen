;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Each home is a numbered temporary holding one tagged value. Variables
;; name cells so a read snapshots the value before the next operand runs.
(defstruct builder arity homes ops literals locals parent captures)
(defvar *body*)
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

;; The tail of the chain is immutable. Popping changes only the current
;; pointer, so an escaped continuation can be invoked more than once.
(defun push-next (next)
  (push next *continuation*)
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

(defun signal-exception (object continuable)
  (cond (*handlers*
         (let ((handler (car *handlers*)))
           (with-handlers (cdr *handlers*)
             (lambda ()
               (unless continuable
                 (push-next (lambda (ignored)
                              (declare (ignore ignored))
                              (signal-exception "handler returned from raise" nil))))
               (tail-call handler object)))))
        (t
         (setf *continuation* nil)
         (push-next (lambda (ignored)
                      (declare (ignore ignored))
                      (error "uncaught Scheme exception ~A" object)))
         (switch-winds nil +unspecified+))))

(defun call/cc (procedure)
  (let ((saved *continuation*) (winds *winds*))
    (tail-call procedure
               (lambda (&rest answers)
                 (setf *continuation* saved)
                 (switch-winds winds (apply #'scheme-values answers))))))

(defun finish-call (value)
  (loop
    (cond ((transfer-p value)
           (unless (functionp (transfer-procedure value))
             (error "expected a Scheme procedure"))
           (setf value (apply (transfer-procedure value) (transfer-arguments value))))
          (*continuation* (setf value (funcall (pop *continuation*) value)))
          (t (return value)))))

(defun home ()
  (prog1 (builder-homes *body*) (incf (builder-homes *body*))))

(defun emit (&rest op)
  (push op (builder-ops *body*)))

(defun result (op &rest operands)
  (let ((dst (home)))
    (apply #'emit op dst operands)
    dst))

(defun literal (value)
  (if (null value) (result :nil)
      (let ((index (length (builder-literals *body*))))
        (push value (builder-literals *body*))
        (result :literal index))))

(defun install-body ()
  (let* ((arity (builder-arity *body*))
         (ops (loop for op in (nreverse (builder-ops *body*)) for id from 1
                    collect (cons id op)))
         (core (egcl.xc::make-core-function :name 'scheme :arity arity
                  :homes (builder-homes *body*) :operations ops))
         (pool (coerce (nreverse (builder-literals *body*)) 'simple-vector)))
    (evergreen.core:install core pool)))

(defun fail (node message &rest args)
  (error "~A: ~A" (syntax-location node) (apply #'format nil message args)))

(defun name-p (value)
  (and (symbolp value) (eq (symbol-package value) (find-package :evergreen.scheme.names))))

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
  (let ((value (syntax-value node)))
    (if (consp value)
        (labels ((walk (tail)
                   (cond ((null tail) nil)
                         ((consp tail) (cons (datum (car tail)) (walk (cdr tail))))
                         (t (datum tail)))))
          (walk value))
        value)))

;; Request just the cells needed by this function. A reference from a
;; grandchild also asks the intermediate closure to forward the cell.
(defun lexical-cell (name)
  (or (cdr (assoc name (builder-locals *body*)))
      (when (builder-parent *body*)
        (let ((outer (let ((*body* (builder-parent *body*))) (lexical-cell name))))
          (when outer
            (let ((dst (home)))
              (push (cons outer dst) (builder-captures *body*))
              (push (cons name dst) (builder-locals *body*))
              dst))))))

(defun cell (node)
  (let ((name (variable-name node)))
    (or (lexical-cell name)
        (let ((binding (gethash name *globals*)))
          (unless binding (fail node "unbound variable ~A" (symbol-name name)))
          (literal binding)))))

(defun compile-sequence (forms next)
  (if (cdr forms)
      (expression (car forms)
                  (lambda (ignored)
                    (declare (ignore ignored))
                    (compile-sequence (cdr forms) next)))
      (if forms (expression (car forms) next) (deliver (literal +unspecified+) next))))

(defun compile-body (arity generate)
  (let* (;; The ABI places the incoming closure environment right after
         ;; the arguments, before we know which cells will be captured.
         (*body* (make-builder :arity arity :parent *body*
                               :homes (if *body* (1+ arity) arity))))
    (emit :return (funcall generate))
    ;; :ENVIRONMENT must be the very first operation. Extract captured
    ;; cells before executing the body in which we discovered them.
    (let ((captures (builder-captures *body*)))
      (when captures
        (let ((body (builder-ops *body*)))
          (setf (builder-ops *body*) nil)
          (let ((env arity))
            (emit :environment env)
            (loop for (capture . more) on captures do
              (emit :car (cdr capture) env)
              (when more (emit :cdr env env))))
          (setf (builder-ops *body*) (nconc body (builder-ops *body*)))))
      (values (install-body) captures))))

(defun closure (arity generate)
  (multiple-value-bind (function captures) (compile-body arity generate)
    (let ((fn (literal function)))
      (if (null captures) fn
          (let ((env (literal nil)))
            (dolist (capture (reverse captures))
              (setf env (result :cons (car capture) env)))
            (emit :poll)
            (result :closure fn env))))))

(defun procedure (node params body)
  (unless body (fail node "missing procedure body"))
  (closure (length params)
    (lambda ()
      (loop for param in params for i from 0 for name = (variable-name param) do
        (when (assoc name (builder-locals *body*)) (fail param "duplicate parameter"))
        (push (cons name (result :cons i (literal nil))) (builder-locals *body*)))
      (compile-sequence body nil))))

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

(defun conditional (node args next)
  (unless (<= 2 (length args) 3) (fail node "expected two or three operands for if"))
  (expression (first args)
    (lambda (test)
      ;; Both branches share a single continuation. Never duplicate
      ;; the rest of the enclosing program for each path through IF.
      (save-next next)
      (let ((dst (home)) (no (gensym)) (done (gensym)))
        (emit :branch-eq test (literal +false+) no)
        (emit :copy dst (expression (second args) nil))
        (emit :jump done)
        (emit :label no)
        (emit :copy dst (if (third args) (expression (third args) nil) (literal +unspecified+)))
        (emit :label done)
        dst))))

(defun define-binding (node args next)
  (unless (and args (cdr args)) (fail node "missing definition"))
  (let* ((header (first args))
         (signature (when (consp (syntax-value header)) (proper-items header)))
         (name (variable-name (if signature (car signature) header)))
         (binding (or (gethash name *globals*)
                      (setf (gethash name *globals*) (list +unspecified+)))))
    (unless (or signature (= 2 (length args))) (fail node "extra definition operands"))
    (flet ((store (value)
             (emit :cell-store (literal binding) value)
             (deliver (literal +unspecified+) next)))
      (if signature (store (procedure node (cdr signature) (cdr args)))
          (expression (second args) #'store)))))

(defun application (forms next &optional ready)
  ;; A later operand may capture the current continuation. Bind each
  ;; computed operand to a private name so the ordinary closure machinery
  ;; can carry the value across that call without re-evaluating it.
  (if forms
      (expression (car forms)
        (lambda (home)
          (let ((key (gensym)))
            (push (cons key home) (builder-locals *body*))
            (application (cdr forms) next (cons key ready)))))
      (progn
        (save-next next)
        (apply #'result :invoke (literal #'tail-call)
               (mapcar #'lexical-cell (reverse ready))))))

(defun expression (node next)
  (let ((value (syntax-value node)))
    (cond ((name-p value) (deliver (result :car (cell node)) next))
          ((null value) (fail node "empty application"))
          ((atom value) (deliver (literal value) next))
          (t
           (let* ((items (proper-items node)) (args (rest items))
                  (head (syntax-value (first items)))
                  (op (and (name-p head) (not (lexical-cell head)) (symbol-name head))))
             (cond
               ((equal op "quote")
                (unless (= (length args) 1) (fail node "quote takes one operand"))
                (deliver (literal (datum (first args))) next))
               ((equal op "if") (conditional node args next))
               ((equal op "begin") (compile-sequence args next))
               ((equal op "lambda")
                (unless args (fail node "missing lambda parameters"))
                (deliver (procedure node (proper-items (first args)) (rest args)) next))
               ((equal op "define") (define-binding node args next))
               ((equal op "set!")
                (unless (= 2 (length args)) (fail node "set! takes two operands"))
                (expression (second args)
                  (lambda (value)
                    (emit :cell-store (cell (first args)) value)
                    (deliver (literal +unspecified+) next))))
               (t (application items next))))))))

(defun execute-form (node)
  (let ((*body* nil) (*continuation* nil) (*winds* nil) (*handlers* nil))
    (finish-call (funcall (compile-body 0 (lambda () (expression node nil)))))))
