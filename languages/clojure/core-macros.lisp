;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Build ordinary Clojure data so macroexpand, user macros and compiled
;; calls all see the same forms. Qualify helpers to avoid capturing locals.
(defun macro-call (operator &rest args)
  (persistent-list (cons (clojure-name operator) args)))

(defun expand-logic (and-p args)
  (cond ((null args) (when and-p :true))
        ((null (cdr args)) (car args))
        (t
         (let ((x (gensym))
               (more (apply #'macro-call (if and-p "clojure.core/and" "clojure.core/or")
                            (cdr args))))
           (macro-call "clojure.core/let" (make-vec x (car args))
                       (if and-p (macro-call "if" x more x) (macro-call "if" x x more)))))))

(defun expand-cond (&rest clauses)
  (when clauses
    (unless (cdr clauses) (error "cond requires test and expression pairs"))
    (macro-call "if" (first clauses) (second clauses)
                (apply #'macro-call "clojure.core/cond" (cddr clauses)))))

(defun expand-condp (predicate expression &rest clauses)
  ;; Evaluate both inputs once. A :>> clause passes the actual match
  ;; to its handler, so the predicate must also run just once per test.
  (let ((pred (gensym)) (value (gensym)))
    (labels ((choose (remaining)
               (cond ((null remaining) (macro-call "evergreen/no-matching-clause" value))
                     ((null (cdr remaining)) (first remaining))
                     (t
                      (let ((test (persistent-list (list pred (first remaining) value))))
                        (if (eq (second remaining) (keyword-name ">>"))
                            (let ((match (gensym)))
                              (macro-call "clojure.core/let" (make-vec match test)
                                          (macro-call "if" match
                                                      (persistent-list (list (third remaining) match))
                                                      (choose (cdddr remaining)))))
                            (macro-call "if" test (second remaining) (choose (cddr remaining)))))))))
      (macro-call "clojure.core/let" (make-vec pred predicate value expression)
                  (choose clauses)))))

(defun expand-defonce (name init)
  (unless (name-p name) (error "defonce requires a symbol"))
  ;; A temporary thread binding does not initialize the root of a Var.
  (macro-call "if" (macro-call "evergreen/has-root" (macro-call "def" name))
              nil (macro-call "def" name init)))

(defun expand-assert (test &optional (message nil supplied))
  (when (assertions-enabled-p)
    (macro-call "if" test nil
                (macro-call "evergreen/assertion-failed"
                            (apply #'macro-call "clojure.core/str" "Assert failed: "
                                   (append (when supplied (list message (string #\Newline)))
                                           (list (macro-call "clojure.core/pr-str"
                                                             (macro-call "quote" test)))))))))

(defun expand-case (test &rest clauses)
  ;; Constants are data. The outer list of a group supplies alternatives,
  ;; all sharing one result expression, even when it expands another macro.
  (let ((table (map-literal)) (results (make-vec)) (value (gensym))
        (has-pairs (cdr clauses)))
    (loop while (cdr clauses) for key = (pop clauses) for result = (pop clauses)
          for keys = (if (seq-p key) (collect-items key) (list key))
          when keys do
            (dolist (constant keys)
              (setf table (map-put table constant (pvec-size results) t)))
            (setf results (conj-one results result)))
    (when (and has-pairs (zerop (pmap-size table)))
      (error "case has no constants in its groups"))
    (macro-call "clojure.core/let" (make-vec value test)
                (apply #'macro-call "case*" value table results clauses))))

(defun expand-dotimes (binding &rest body)
  (unless (and (pvec-p binding) (= (pvec-size binding) 2) (name-p (vec-nth binding 0)))
    (error "dotimes expects [name count]"))
  ;; Evaluate the bound in the outer scope, even if the index shadows
  ;; a name in the count expression. The increment never exceeds limit.
  (let ((index (vec-nth binding 0)) (limit (gensym)))
    (macro-call "clojure.core/let"
                (make-vec limit (macro-call "clojure.core/long" (vec-nth binding 1)))
                (macro-call "clojure.core/loop" (make-vec index 0)
                            (apply #'macro-call "clojure.core/when"
                                   (macro-call "clojure.core/<" index limit)
                                   (append body (list (macro-call "recur"
                                                                  (macro-call "clojure.core/inc" index)))))))))

(defun expand-conditional-binding (kind binding body &optional alternative)
  (unless (and (pvec-p binding) (= (pvec-size binding) 2))
    (error "expected a binding vector with two forms"))
  ;; Test the value before destructuring. The new names are out of
  ;; scope in the alternative, even when they shadow an outer binding.
  (let* ((x (gensym))
         (init (vec-nth binding 1))
         (value (if (eq kind :first) (macro-call "clojure.core/seq" init) init))
         (bound (if (eq kind :first) (macro-call "clojure.core/first" x) x))
         (then (apply #'macro-call "clojure.core/let" (make-vec (vec-nth binding 0) bound) body)))
    (macro-call "clojure.core/let" (make-vec x value)
                (if (eq kind :some)
                    (macro-call "if" (macro-call "clojure.core/nil?" x) alternative then)
                    (macro-call "if" x then alternative)))))

(defun thread-step (value step last-p)
  (if (seq-p step)
      (let ((items (collect-items step)))
        (with-meta (persistent-list
                    (if last-p (cons (car items) (append (cdr items) (list value)))
                        (list* (car items) value (cdr items))))
                   (metadata step)))
      (persistent-list (list step value))))

(defun expand-thread (last-p value steps)
  (dolist (step steps value)
    (setf value (thread-step value step last-p))))

(defun expand-doto (value &rest steps)
  ;; Every step receives the same object, regardless of earlier results.
  (let ((x (gensym)))
    (apply #'macro-call "clojure.core/let" (make-vec x value)
           (append (loop for step in steps collect (thread-step x step nil)) (list x)))))

(defun expand-as-thread (value name &rest steps)
  ;; Leave the last expression in the body so it inherits tail position.
  (let ((bindings (make-vec name value)))
    (loop while (cdr steps) do
      (setf bindings (conj-one (conj-one bindings name) (pop steps))))
    (macro-call "clojure.core/let" bindings (if steps (car steps) name))))

(defun expand-guarded-thread (operator conditional-p value steps)
  (let ((x (gensym)))
    (when (and conditional-p (oddp (length steps)))
      (error "conditional threading requires test and expression pairs"))
    (apply #'expand-as-thread value x
           (loop while steps collect
             (if conditional-p
                 (macro-call "if" (pop steps) (macro-call operator x (pop steps)) x)
                 (macro-call "if" (macro-call "clojure.core/nil?" x) nil
                             (macro-call operator x (pop steps))))))))

(defun expand-comprehension (bindings body lazy-p)
  (unless (and (pvec-p bindings) (evenp (pvec-size bindings)))
    (error "expected a vector of comprehension binding pairs"))
  ;; Each generator owns a loop. A failed :when jumps to its next item,
  ;; while a failed :while ends only this generator. Lazy results capture
  ;; the remaining input in a fresh call, leaving it unevaluated.
  (labels ((generator (pairs)
             (when (keyword-value-p (first pairs))
               (error "expected a binding before a comprehension modifier"))
             (let* ((pattern (first pairs)) (input (second pairs))
                    (step (gensym)) (xs (gensym)) (s (gensym))
                    (skip (macro-call "recur" (macro-call "clojure.core/next" s)))
                    (tail (persistent-list (list step (macro-call "clojure.core/rest" s)))))
               (labels ((emit-item (more)
                          (cond ((and more (keyword-value-p (first more)))
                                 (let ((key (first more)) (arg (second more))
                                       (then (emit-item (cddr more))))
                                   (cond ((eq key (keyword-name "let"))
                                          (macro-call "clojure.core/let" arg then))
                                         ((eq key (keyword-name "when"))
                                          (macro-call "if" arg then skip))
                                         ((eq key (keyword-name "while"))
                                          (macro-call "if" arg then))
                                         (t (error "unknown comprehension modifier ~A" key)))))
                                ((not lazy-p)
                                 (macro-call "do" (if more (generator more) body) skip))
                                (more (macro-call "clojure.core/concat" (generator more) tail))
                                (t (macro-call "clojure.core/cons" body tail)))))
                 (let* ((value (macro-call "clojure.core/first" s))
                        (item (macro-call "clojure.core/let" (make-vec pattern value)
                                          (emit-item (cddr pairs))))
                        (start (macro-call "clojure.core/seq" (if lazy-p xs input)))
                        (scan (macro-call "clojure.core/loop" (make-vec s start)
                                          (macro-call "if" s item))))
                   (if lazy-p
                       (persistent-list
                        (list (macro-call "clojure.core/fn" step (make-vec xs)
                                          (macro-call "clojure.core/lazy-seq" scan))
                              input))
                       scan))))))
    (let* ((pairs (collect-items bindings)) (key (first pairs)))
      (cond ((null pairs)
             (if lazy-p (error "for requires at least one binding") body))
            ((and (not lazy-p) (keyword-value-p key))
             (let ((inner (macro-call "clojure.core/doseq" (apply #'make-vec (cddr pairs)) body)))
               (cond ((eq key (keyword-name "let"))
                      (macro-call "clojure.core/let" (second pairs) inner))
                     ((or (eq key (keyword-name "when")) (eq key (keyword-name "while")))
                      (macro-call "if" (second pairs) (macro-call "do" inner nil)))
                     (t (error "unknown comprehension modifier ~A" key)))))
            (t (generator pairs))))))

(defun expand-letfn (specs &rest body)
  (unless (pvec-p specs) (error "letfn expects a vector"))
  (let ((pairs (make-vec)))
    (dolist (spec (collect-items specs))
      (unless (seq-p spec) (error "expected a function definition"))
      (let ((parts (collect-items spec)))
        (setf pairs (conj-one (conj-one pairs (first parts))
                              (apply #'macro-call "clojure.core/fn" parts)))))
    (apply #'macro-call "letfn*" pairs body)))

(defun expand-with-redefs (bindings &rest body)
  (unless (and (pvec-p bindings) (evenp (pvec-size bindings)))
    (error "with-redefs expects a vector of Var and value pairs"))
  (let ((args (loop for (name value) on (collect-items bindings) by #'cddr
                    append (list (macro-call "var" name) value))))
    (macro-call "clojure.core/with-redefs-fn"
                (apply #'macro-call "clojure.core/hash-map" args)
                (apply #'macro-call "fn*" (make-vec) body))))

(defun expand-with-precision (precision &rest body)
  (let ((mode "HALF_UP"))
    (when (eq (first body) (keyword-name "rounding"))
      (unless (name-p (second body)) (error "expected a rounding mode"))
      (setf mode (symbol-name (second body)) body (cddr body)))
    (apply #'macro-call "clojure.core/binding"
           (make-vec (clojure-name "clojure.core/*math-context*")
                     (macro-call "evergreen/math-context" precision mode))
           body)))

(defun expand-with-open (bindings &rest body)
  (unless (and (pvec-p bindings) (evenp (pvec-size bindings)))
    (error "with-open expects a vector of name and resource pairs"))
  ;; Nest each subsequent initializer inside the earlier cleanup boundary.
  (let ((form (apply #'macro-call "do" body)))
    (loop for i from (- (pvec-size bindings) 2) downto 0 by 2
          for name = (vec-nth bindings i) do
      (unless (name-p name) (error "with-open requires a symbol"))
      (setf form
            (macro-call "clojure.core/let" (make-vec name (vec-nth bindings (1+ i)))
                        (macro-call "try" form
                                    (macro-call "finally" (macro-call "evergreen/close" name))))))
    form))

(defun install-core-macros ()
  (flet ((register (name expander)
           (let ((key (concatenate 'string "clojure.core/" name))
                 (fn (lambda (form env &rest args)
                       (declare (ignore form env))
                       (apply expander args))))
             (setf (gethash key *vars*) (list fn key (map-literal (keyword-name "macro") :true))
                   (gethash key *macros*) fn))))
    (register "letfn" #'expand-letfn)
    (register "defonce" #'expand-defonce)
    (register "with-redefs" #'expand-with-redefs)
    (register "with-open" #'expand-with-open)
    (register "with-precision" #'expand-with-precision)
    (register "pvalues" (lambda (&rest expressions)
                          (apply #'macro-call "clojure.core/pcalls"
                                 (loop for expr in expressions
                                       collect (macro-call "fn*" (make-vec) expr)))))
    (register "locking" (lambda (object &rest body)
                          (macro-call "evergreen/call-with-monitor" object
                                      (apply #'macro-call "fn*" (make-vec) body))))
    (register "bound-fn" (lambda (&rest body)
                           (macro-call "clojure.core/bound-fn*"
                                       (apply #'macro-call "clojure.core/fn" body))))
    (register "defmulti" #'expand-defmulti)
    (register "defmethod" #'expand-defmethod)
    (register "declare"
              (lambda (&rest names)
                (apply #'macro-call "do"
                       (loop for name in names
                             for tags = (put (metadata name) (keyword-name "declared") :true)
                             collect (macro-call "def" (with-meta name tags))))))
    (register "dotimes" #'expand-dotimes)
    (register "with-in-str"
              (lambda (text &rest body)
                (apply #'macro-call "clojure.core/binding"
                       (make-vec (clojure-name "clojure.core/*in*")
                                 (macro-call "evergreen/string-reader" text))
                       body)))
    (register "with-out-str" (lambda (&rest body)
                               (macro-call "evergreen/capture-output"
                                           (apply #'macro-call "fn*" (make-vec) body))))
    (register "defn-" (lambda (name &rest declarations)
                        (unless (name-p name) (error "defn- expects a function name"))
                        (let ((tags (put (metadata name) (keyword-name "private") :true)))
                          (apply #'macro-call "clojure.core/defn" (with-meta name tags) declarations))))
    (register "delay" (lambda (&rest body)
                        (macro-call "new" (clojure-name "clojure.lang.Delay")
                                    (apply #'macro-call "fn*" (make-vec) body))))
    (register "for" (lambda (bindings body) (expand-comprehension bindings body t)))
    (register "doseq" (lambda (bindings &rest body)
                        (expand-comprehension bindings (apply #'macro-call "do" body) nil)))
    ;; The reference macro evaluates the volatile expression once for
    ;; the reset target and again for the read, in that order.
    (register "vswap!" (lambda (ref fn &rest args)
                         (macro-call "clojure.core/vreset!" ref
                                     (persistent-list
                                      (list* fn (macro-call "clojure.core/deref" ref) args)))))
    (register "and" (lambda (&rest args) (expand-logic t args)))
    (register "or" (lambda (&rest args) (expand-logic nil args)))
    (register "cond" #'expand-cond)
    (register "condp" #'expand-condp)
    (register "comment" (lambda (&rest body) (declare (ignore body)) nil))
    (register "assert" #'expand-assert)
    (register "case" #'expand-case)
    (register "when" (lambda (test &rest body)
                       (macro-call "if" test (apply #'macro-call "do" body))))
    (register "when-not" (lambda (test &rest body)
                           (macro-call "if" test nil (apply #'macro-call "do" body))))
    (register "if-not" (lambda (test yes &optional (no nil supplied))
                         (if supplied
                             (macro-call "if" (macro-call "clojure.core/not" test) yes no)
                             (macro-call "clojure.core/if-not" test yes nil))))
    (register "if-let" (lambda (binding yes &optional (no nil supplied))
                         (if supplied
                             (expand-conditional-binding :let binding (list yes) no)
                             (macro-call "clojure.core/if-let" binding yes nil))))
    (register "if-some" (lambda (binding yes &optional (no nil supplied))
                          (if supplied
                              (expand-conditional-binding :some binding (list yes) no)
                              (macro-call "clojure.core/if-some" binding yes nil))))
    (register "when-let" (lambda (binding &rest body)
                           (expand-conditional-binding :let binding body)))
    (register "when-some" (lambda (binding &rest body)
                            (expand-conditional-binding :some binding body)))
    (register "when-first" (lambda (binding &rest body)
                             (expand-conditional-binding :first binding body)))
    (register "->" (lambda (value &rest steps) (expand-thread nil value steps)))
    (register "->>" (lambda (value &rest steps) (expand-thread t value steps)))
    (register "as->" #'expand-as-thread)
    (register "doto" #'expand-doto)
    (register "some->" (lambda (value &rest steps)
                         (expand-guarded-thread "clojure.core/->" nil value steps)))
    (register "some->>" (lambda (value &rest steps)
                          (expand-guarded-thread "clojure.core/->>" nil value steps)))
    (register "cond->" (lambda (value &rest steps)
                         (expand-guarded-thread "clojure.core/->" t value steps)))
    (register "cond->>" (lambda (value &rest steps)
                          (expand-guarded-thread "clojure.core/->>" t value steps)))))
