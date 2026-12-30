;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defvar *namespace*)
(defvar *vars*)

(defun fail (node message &rest args)
  (error "~A: ~A" (form-location node) (apply #'format nil message args)))

(defun name-p (value)
  (and (symbolp value)
       (or (null (symbol-package value))
           (eq (symbol-package value) (find-package :evergreen.clojure.names)))))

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
    (or (gethash (qualify name) *vars*)
        (gethash (concatenate 'string "clojure.core/" name) *vars*)
        (fail node "unbound name ~A" name))))

(defun body-forms (forms target)
  (if forms
      (loop for (node . more) on forms
            for dst = (expression node (unless more target))
            finally (return dst))
      (literal nil)))

(defun loop-body (forms slots)
  (let ((header (gensym)))
    (emit :label header)
    (emit :poll)
    (body-forms forms (cons header slots))))

(defun recur-form (node args target)
  (unless target (fail node "recur must be in tail position inside loop or fn"))
  (unless (= (length args) (length (cdr target))) (fail node "wrong recur arity"))
  ;; Snapshot every argument before assigning any iteration slot. An
  ;; operand may refer directly to a slot another operand will replace.
  (let ((values (loop for arg in args collect (result :copy (expression arg)))))
    (loop for dst in (cdr target) for value in values do (emit :copy dst value))
    (emit :jump (car target))
    (literal nil)))

(defun let-form (node args target loop-p)
  (let ((pairs (bindings (first args)))
        (outer (builder-locals *body*)) (slots nil))
    (unless (evenp (length pairs)) (fail node "incomplete binding pair"))
    (loop for (name value) on pairs by #'cddr do
      (let ((dst (expression value)))
        (when loop-p
          (setf dst (result :copy dst))
          (push dst slots))
        (push (cons (identifier name) dst) (builder-locals *body*))))
    (prog1 (if loop-p (loop-body (rest args) (nreverse slots))
               (body-forms (rest args) target))
      (setf (builder-locals *body*) outer))))

(defun function-dispatch (fixed variadic named)
  ;; Each branch is an ordinary Core closure. Pass an optional self
  ;; reference separately so recur still has exactly the source slots.
  (lambda (&rest functions)
    (let ((branches (mapcar (lambda (entry) (cons (car entry) (nth (cdr entry) functions)))
                            fixed))
          (rest-fn (when variadic (nth (cdr variadic) functions))))
      (labels ((invoke (&rest args)
                 (let* ((count (length args)) (branch (cdr (assoc count branches))))
                   (unless branch
                     (unless (and variadic (>= count (car variadic)))
                       (error "no function body accepts ~D arguments" count))
                     (let* ((n (car variadic)) (tail (nthcdr n args)))
                       (setf args (append (subseq args 0 n)
                                          (list (when tail (persistent-list tail))))
                             branch rest-fn)))
                   (apply branch (if named (cons #'invoke args) args)))))
        #'invoke))))

(defun fn-branch (self params body)
  (let ((start (if self 1 0)))
    (closure (+ start (length params))
      (lambda ()
        (when self (push (cons self 0) (builder-locals *body*)))
        (loop for param in params for i from start for name = (identifier param) do
          (when (assoc name (builder-locals *body*)) (fail param "duplicate parameter"))
          (push (cons name i) (builder-locals *body*)))
        (loop-body body (loop repeat (length params) for i from start collect i))))))

(defun fn-form (node args)
  (let* ((self (when (and args (name-p (form-value (car args)))) (identifier (pop args))))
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
             (push (fn-branch self params body) bodies))
    (when (and variadic (some (lambda (entry) (> (car entry) (car variadic))) fixed))
      (fail node "fixed arity exceeds variadic minimum"))
    (if (or self variadic (cdr bodies))
        (apply #'result :invoke (literal (function-dispatch fixed variadic self)) (nreverse bodies))
        (car bodies))))

(defun def-form (node args functionp)
  (let* ((name (qualify (symbol-name (identifier (first args)))))
         (cell (or (gethash name *vars*) (setf (gethash name *vars*) (list nil name)))))
    (unless (or functionp (= (length args) 2)) (fail node "expected a name and value"))
    (let ((dst (if functionp (fn-form node (rest args)) (expression (second args)))))
      (emit :cell-store (literal cell) dst)
      (literal cell))))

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

(defun expression (node &optional target)
  (let ((value (form-value node)))
    (cond ((name-p value)
           (or (lexical-home value) (result :car (literal (var-cell node)))))
          ((map-form-p value)
           (apply #'result :invoke
                  (literal (if (map-form-set-p value) #'set-literal #'map-literal))
                  (mapcar #'expression (map-form-items value))))
          ((vector-form-p value)
           (apply #'result :invoke (literal #'make-vec)
                  (mapcar #'expression (vector-form-items value))))
          ((atom value) (literal value))
          (t
           (let* ((head (form-value (car value))) (args (cdr value))
                  (op (and (name-p head) (symbol-name head))))
             (cond ((equal op "quote")
                    (unless (= (length args) 1) (fail node "quote takes one argument"))
                    (literal (quoted-data (first args))))
                   ((equal op "if") (if-form node args target))
                   ((equal op "do") (body-forms args target))
                   ((equal op "let") (let-form node args target nil))
                   ((equal op "loop") (let-form node args nil t))
                   ((equal op "recur") (recur-form node args target))
                   ((equal op "lazy-seq")
                    (result :invoke (literal #'deferred)
                            (closure 0 (lambda () (loop-body args nil)))))
                   ((equal op "fn") (fn-form node args))
                   ((equal op "def") (def-form node args nil))
                   ((equal op "defn") (def-form node args t))
                   ((and (equal op "+") (= (length args) 2))
                    (let ((homes (mapcar #'expression value)))
                      (binary-add homes (form-location node) (lambda () (apply #'result :invoke homes)))))
                   (t (apply #'result :invoke (mapcar #'expression value)))))))))

(defun top-level (node)
  (let ((*core-name* 'clojure) (value (form-value node)))
    (if (and (consp value) (eq (form-value (car value)) (intern "ns" :evergreen.clojure.names)))
        (progn
          (unless (= (length value) 2) (fail node "expected a namespace name"))
          (setf *namespace* (symbol-name (identifier (second value))))
          nil)
        (funcall (compile-body 0 (lambda () (expression node)))))))
