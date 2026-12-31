;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Each new Var has its own placeholder until its first root assignment.
(defstruct (unbound-root (:constructor unbound-root (name))) name)

(defun keyword-value-p (x)
  (and (symbolp x)
       (if (symbol-package x)
           (eq (symbol-package x) (find-package :evergreen.clojure.keywords))
           (get x 'explicit-keyword))))

(defun callable-p (x)
  (or (functionp x) (multi-fn-p x) (editable-p x) (consp x) (keyword-value-p x) (name-p x) (pvec-p x)
      (promise-p x) (unbound-root-p x) (and (pmap-p x) (not (pmap-record x)))))

(defun call-target (x)
  ;; Native functions stay on the ordinary Core call path. Resolve Vars
  ;; at invocation time so that a saved Var sees later redefinitions.
  (cond ((functionp x) x)
        ((multi-fn-p x) (multi-call x))
        ((unbound-root-p x)
         (lambda (&rest args)
           (declare (ignore args))
           (error 'invalid-reference-state
                  :format-control "Attempting to call unbound fn: #'~A"
                  :format-arguments (list (unbound-root-name x)))))
        ((promise-p x) (lambda (value) (deliver-answer x t value)))
        ((consp x) (lambda (&rest args) (apply (call-target (var-value x)) args)))
        ((or (keyword-value-p x) (name-p x))
         (lambda (collection &optional default) (lookup collection x default)))
        ((editable-p x)
         (if (pvec-p (transient-value x))
             (lambda (index) (vec-nth (transient-value x) (vector-index index)))
             (lambda (key &optional default) (lookup x key default))))
        ((pvec-p x) (lambda (index) (vec-nth x (vector-index index))))
        ((and (pmap-p x) (not (pmap-record x)))
         (if (pmap-set-p x) (lambda (key) (lookup x key))
             (lambda (key &optional default) (lookup x key default))))
        (t (error "value is not callable"))))

(defun emit-call (homes)
  ;; The operator and arguments have already been evaluated once.
  ;; A native function is called as it is. Only a Var, keyword, symbol or
  ;; collection in operator position asks CALL-TARGET for a function. The
  ;; two calls are separate so that neither result crosses a join, which
  ;; T2 cannot always lower.
  (let ((fn (car homes)) (dst (home)) (other (gensym)) (done (gensym)))
    (emit :branch-nil (result :tag-test fn (literal t) :function) other)
    (apply #'emit :invoke dst fn (cdr homes))
    (emit :jump done)
    (emit :label other)
    (apply #'emit :invoke dst (result :invoke (literal #'call-target) fn) (cdr homes))
    (emit :label done)
    dst))

(defun complement-function (fn)
  (lambda (&rest args)
    (if (member (apply (call-target fn) args) '(nil :false)) :true :false)))

(defun partial-function (fn &rest fixed)
  (if fixed
      (lambda (&rest args) (apply (call-target fn) (append fixed args)))
      fn))

(defun juxtapose-functions (first &rest others)
  (let ((functions (cons first others)))
    (lambda (&rest args)
      (let ((values (make-vec)))
        (dolist (fn functions values)
          (setf values (conj-one values (apply (call-target fn) args))))))))

(defun default-arguments (fn x &optional (y nil two) z)
  (flet ((direct (a &optional (b nil have-b) (c nil have-c) &rest more)
           ;; Even with three defaults a two-argument call stays binary.
           (cond (have-c (apply (call-target fn) (or a x) (or b y) (or c z) more))
                 (have-b (funcall (call-target fn) (or a x) (or b y)))
                 (two (error "fnil wrapper expects at least two arguments"))
                 (t (funcall (call-target fn) (or a x)))))
         (spread (a b c tail)
           (seq-apply fn (or a x) (or b y) (or c z) tail)))
    (register-variadic #'direct 3 nil #'spread)))

(defun predicate-group (all-p first others)
  (let* ((predicates (cons first others))
         (many (cdddr predicates)))
    (labels ((run (initial tail)
               (let ((last nil))
                 (flet ((check (pred x)
                          (setf last (funcall (call-target pred) x))
                          (if (member last '(nil :false))
                              (when all-p (return-from run :false))
                              (unless all-p (return-from run last)))))
                   ;; JVM Clojure tests the first three arguments predicate by
                   ;; predicate. With up to three predicates it then visits
                   ;; each remaining argument once, trying every predicate.
                   (dolist (pred predicates)
                     (dolist (x initial) (check pred x)))
                   (if many
                       (dolist (pred predicates)
                         (loop for s = tail then (seq-next s) while s do
                           (check pred (seq-head s))))
                       (loop for s = tail then (seq-next s) while s do
                         (dolist (pred predicates) (check pred (seq-head s)))))
                   ;; Fixed-arity some-fn can return a final false. A failed
                   ;; search over a sequence always returns nil.
                   (cond (all-p :true) ((or many tail) nil) (t last)))))
             (direct (&rest args)
               (if (cdddr args)
                   (run (subseq args 0 3) (persistent-list (cdddr args)))
                   (run args nil))))
      (register-variadic #'direct 3 nil (lambda (a b c tail) (run (list a b c) tail))))))

(defun callable-procedures (bind)
  (funcall bind "fnil" #'default-arguments)
  (funcall bind "some-fn" (lambda (first &rest more) (predicate-group nil first more)))
  (funcall bind "every-pred" (lambda (first &rest more) (predicate-group t first more)))
  (funcall bind "complement" #'complement-function)
  (funcall bind "partial" #'partial-function)
  (funcall bind "juxt" #'juxtapose-functions)
  (funcall bind "ifn?" (lambda (x) (if (callable-p x) :true :false)))
  (funcall bind "fn?" (lambda (x) (if (functionp x) :true :false)))
  (funcall bind "keyword?" (lambda (x) (if (keyword-value-p x) :true :false))))
