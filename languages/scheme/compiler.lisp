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

(defun finish-call (value)
  (loop while (transfer-p value) do
    (setf value (apply (transfer-procedure value) (transfer-arguments value))))
  value)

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
         (bytes (egcl.xc::emit-core-t1 core 1 1))
         (pool (coerce (nreverse (builder-literals *body*)) 'simple-vector)))
    (egcl-prim:install-code (coerce bytes 'simple-vector) (vector #() #() #() pool))))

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

(defun compile-sequence (forms tailp)
  (if forms
      (loop for (form . more) on forms
            if more do (expression form)
            else return (expression form tailp))
      (literal +unspecified+)))

(defun compile-body (parameters forms)
  (let* ((arity (length parameters))
         ;; The ABI places the incoming closure environment right after
         ;; the arguments, before we know which cells will be captured.
         (*body* (make-builder :arity arity :parent *body*
                               :homes (if *body* (1+ arity) arity))))
    (loop for param in parameters for i from 0 for name = (variable-name param) do
      (when (assoc name (builder-locals *body*)) (fail param "duplicate parameter"))
      (push (cons name (result :cons i (literal nil))) (builder-locals *body*)))
    (emit :return (compile-sequence forms t))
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

(defun procedure (node params body)
  (unless body (fail node "missing procedure body"))
  (multiple-value-bind (function captures) (compile-body params body)
    (let ((fn (literal function)))
      (if (null captures) fn
          (let ((env (literal nil)))
            (dolist (capture (reverse captures))
              (setf env (result :cons (car capture) env)))
            (emit :poll)
            (result :closure fn env))))))

(defun conditional (node args tailp)
  (unless (<= 2 (length args) 3) (fail node "expected two or three operands for if"))
  (let ((dst (home)) (no (gensym)) (done (gensym)))
    (emit :branch-eq (expression (first args)) (literal +false+) no)
    (emit :copy dst (expression (second args) tailp))
    (emit :jump done)
    (emit :label no)
    (emit :copy dst (if (third args) (expression (third args) tailp) (literal +unspecified+)))
    (emit :label done)
    dst))

(defun define-binding (node args)
  (when (builder-parent *body*) (fail node "internal definitions are not supported yet"))
  (unless (and args (cdr args)) (fail node "missing definition"))
  (let* ((header (first args))
         (signature (when (consp (syntax-value header)) (proper-items header)))
         (name (variable-name (if signature (car signature) header)))
         (binding (or (gethash name *globals*)
                      (setf (gethash name *globals*) (list +unspecified+)))))
    (unless (or signature (= 2 (length args))) (fail node "extra definition operands"))
    (emit :cell-store (literal binding)
          (if signature (procedure node (cdr signature) (cdr args))
              (expression (second args))))
    (literal +unspecified+)))

(defun expression (node &optional tailp)
  (let ((value (syntax-value node)))
    (cond ((name-p value) (result :car (cell node)))
          ((null value) (fail node "empty application"))
          ((atom value) (literal value))
          (t
           (let* ((items (proper-items node)) (args (rest items))
                  (head (syntax-value (first items)))
                  (op (and (name-p head) (not (lexical-cell head)) (symbol-name head))))
             (cond
               ((equal op "quote")
                (unless (= (length args) 1) (fail node "quote takes one operand"))
                (literal (datum (first args))))
               ((equal op "if") (conditional node args tailp))
               ((equal op "begin") (compile-sequence args tailp))
               ((equal op "lambda")
                (unless args (fail node "missing lambda parameters"))
                (procedure node (proper-items (first args)) (rest args)))
               ((equal op "define") (define-binding node args))
               ((equal op "set!")
                (unless (= 2 (length args)) (fail node "set! takes two operands"))
                (emit :cell-store (cell (first args)) (expression (second args)))
                (literal +unspecified+))
               (t (let ((homes (mapcar #'expression items)))
                    (if tailp
                        (apply #'result :invoke (literal #'tail-call) homes)
                        (result :invoke (literal #'finish-call)
                                (apply #'result :invoke homes)))))))))))

(defun execute-form (node)
  (let ((*body* nil))
    (finish-call (funcall (compile-body nil (list node))))))
