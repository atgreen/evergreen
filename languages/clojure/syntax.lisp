;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun clojure-name (text)
  (intern text :evergreen.clojure.names))

(defun prefixed-form (where name arg)
  (form (list (form (clojure-name name) where) arg) where))

(defun special-symbol-p (name)
  ;; The pinned JVM classifies these symbols even when the underlying
  ;; host operation is unavailable. Metadata does not change identity.
  (and (name-p name)
       (let ((text (symbol-name name)))
         (and (member text '("&" "." "case*" "catch" "clojure.core/import*" "def"
                             "deftype*" "do" "finally" "fn*" "if" "let*" "letfn*"
                             "loop*" "monitor-enter" "monitor-exit" "new" "quote"
                             "recur" "reify*" "set!" "throw" "try" "var") :test #'equal)
              (eq (original-name name) (clojure-name text))))))

(defun template-name (name fresh)
  (let* ((text (symbol-name name)) (length (length text)))
    (cond ((and (> length 1) (find #\/ text)) (clojure-name (resolve-name text)))
          ((and (plusp length) (char= #\# (char text (1- length))))
           (or (gethash name fresh)
               (setf (gethash name fresh)
                     (gensym (concatenate 'string (subseq text 0 (1- length)) "__")))))
          ((special-symbol-p name) name)
          ((find-var-cell (resolve-name text)) (clojure-name (resolve-name text)))
          (t
           (let ((core (concatenate 'string "clojure.core/" text)))
             (clojure-name
              (if (or (find-var-cell core)
                      (member text '("let" "loop" "fn" "defn" "binding" "dosync" "future" "lazy-seq" "defmacro")
                              :test #'equal))
                  core (qualify text))))))))

(defun syntax-quote (node)
  ;; Lower templates to ordinary Clojure calls. Each expression under
  ;; unquote is compiled in its original lexical scope exactly once.
  (let ((fresh (make-hash-table :test 'eq)))
    (labels ((call (where name &rest args)
               (form (cons (form (clojure-name name) where) args) where))
             (marker (x word)
               (and (consp x) (eq (form-value (car x)) (clojure-name word))))
             (piece (item)
               (let ((x (form-value item)))
                 (if (marker x "clojure.core/unquote-splicing")
                     (second x)
                     (call (form-location item) "clojure.core/list" (walk item)))))
             (join (where items)
               (apply #'call where "clojure.core/concat" (mapcar #'piece items)))
             (build (where constructor items)
               (call where "clojure.core/apply" (form (clojure-name constructor) where)
                     (join where items)))
             (walk (item)
               (let ((m (form-metadata item)) (where (form-location item)))
                 (if m
                     (call where "clojure.core/with-meta"
                           (template (form (form-value item) where))
                           (walk (source-form m where)))
                     (template item))))
             (template (item)
               (let ((x (form-value item)) (where (form-location item)))
                 (cond ((marker x "clojure.core/unquote") (second x))
                       ((marker x "clojure.core/unquote-splicing")
                        (fail item "splice outside a collection"))
                       ((name-p x) (prefixed-form where "quote" (form (template-name x fresh) where)))
                       ((consp x) (call where "clojure.core/seq" (join where x)))
                       ((vector-form-p x) (build where "clojure.core/vector" (vector-form-items x)))
                       ((map-form-p x)
                        (build where (if (map-form-set-p x) "clojure.core/hash-set"
                                         "clojure.core/hash-map")
                               (map-form-items x)))
                       (t item)))))
      (walk node))))


(defun operator-name (items)
  (when (consp items)
    (let ((head (form-value (first items))))
      (when (name-p head)
        (let ((name (symbol-name head)))
          (if (eql 0 (search "clojure.core/" name))
              (subseq name (length "clojure.core/")) name))))))

(defun macro-function-for (name)
  (when (name-p name)
    (let* ((text (symbol-name name))
           (resolved (resolve-name text)))
      (gethash (if (or (find-var-cell resolved) (find #\/ text))
                   resolved (concatenate 'string "clojure.core/" text))
               *macros*))))

(defun expansion-environment ()
  ;; Report lexical names, without exposing compiler temporaries as values.
  (let ((names nil))
    (dolist (name (lexical-names) names)
      (when (name-p name) (setf names (put names name :true))))))

(defun expand-data (x &optional once env)
  ;; A threaded call can expose a new operator that names a local.
  (loop repeat 256
        for head = (and (seq-p x) (seq-head (as-seq x)))
        for fn = (macro-function-for head)
        when (or (null fn) (lookup env head)) return x
        do (setf x (apply fn x env (collect-items (seq-tail (as-seq x)))))
           (when once (return x))
        finally (error "macro expansion limit exceeded")))

(defun source-form (x where)
  ;; A macro produces ordinary Clojure data. Rebuild reader nodes with
  ;; the call location so errors in generated code point at the use.
  (labels ((wrap (item) (source-form item where)))
    (let* ((value (cond ((consp x) (var-literal x))
                        ((name-p x) (original-name x))
                        ((seq-p x) (or (mapcar #'wrap (collect-items x)) :empty))
                        ((pvec-p x) (vector-form (mapcar #'wrap (collect-items x))))
                        ((pmap-p x)
                         (let ((items nil))
                           (each-entry x (lambda (k v)
                                           (push (wrap k) items)
                                           (unless (pmap-set-p x) (push (wrap v) items))))
                           (map-form (nreverse items) (pmap-set-p x))))
                        (t x)))
           (node (form value where)))
      (setf (form-metadata node) (metadata x))
      node)))

(defun expand-use (node)
  (let* ((items (form-value node))
         (head (and (consp items) (form-value (car items)))))
    (if (and (macro-function-for head) (not (member head (lexical-names))))
        (progn
          (check-visibility (car items) (var-cell (car items)))
          (source-form (expand-data (quoted-data node) nil (expansion-environment))
                       (form-location node)))
        node)))

(defun macro-parameters (node clauses)
  ;; The first two parameters receive the invocation and lexical names.
  ;; The remaining parameters use the same arity checking as defn.
  (let* ((where (form-location node))
         (implicit (list (form (clojure-name "&form") where)
                         (form (clojure-name "&env") where))))
    (unless clauses (fail node "missing macro body"))
    (labels ((augment (parts)
               (unless (consp parts) (fail node "expected a macro signature"))
               (let* ((params (car parts)) (names (append implicit (bindings params))))
                 (cons (form (vector-form names) (form-location params)) (cdr parts)))))
      (if (vector-form-p (form-value (car clauses)))
          (augment clauses)
          (loop for branch in clauses collect
            (form (augment (form-value branch)) (form-location branch)))))))

(defun install-macro (node args)
  (unless (cdr args) (fail node "missing macro body"))
  (let ((var (funcall (compile-form (lambda () (def-form node args :macro))))))
    (setf (gethash (second var) *macros*) (car var))
    var))
