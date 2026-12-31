;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; Each lexical frame maps the *identity* of a source identifier to a
;; variable or a transformer. A fresh name from a template falls back to
;; the bindings at the definition, even if the use shadows its spelling.
(defvar *origins* (make-hash-table :test 'eq :weakness :key))
(defvar *syntax-environment*)

(defun resolved (name env)
  (or (loop for frame in env thereis (gethash name frame))
      (let ((origin (gethash name *origins*)))
        (if origin (resolved (car origin) (cdr origin)) name))))

(defun introduced (name env)
  (let ((fresh (make-symbol (symbol-name name))))
    (setf (gethash fresh *origins*) (cons name env))
    fresh))

(defun at (node value)
  (make-syntax :location (syntax-location node) :value value :paths (syntax-paths node)))

(defstruct transformer literals dots rules environment)
(defstruct (repetitions (:constructor repetitions (items))) items)

(defun parse-transformer (node env)
  (let* ((parts (proper-items node))
         (args (cdr parts))
         (custom (and args (name-p (syntax-value (car args)))))
         (dots (and custom (variable-name (pop args)))))
    (unless (and parts (cdr args)
                 (eq (resolved (variable-name (car parts)) env) (identifier "syntax-rules")))
      (fail node "expected syntax-rules"))
    (let ((literals (mapcar #'variable-name (proper-items (pop args)))))
      (dolist (rule args)
        (let ((pair (proper-items rule)))
          (unless (and (= (length pair) 2) (consp (syntax-value (car pair))))
            (fail rule "expected a macro pattern and template"))))
      (make-transformer :literals literals :environment env :rules args :dots dots))))

(defun identifiers-in (node)
  (let ((names nil))
    (labels ((visit (x)
               (cond ((syntax-p x) (visit (syntax-value x)))
                     ((consp x) (visit (car x)) (visit (cdr x)))
                     ((simple-vector-p x) (map nil #'visit x))
                     ((name-p x) (pushnew x names)))))
      (visit node)
      names)))

(defun pair-count (items)
  (loop for tail = items then (cdr tail) while (consp tail) count t))

(defun dots-p (macro node)
  (let ((name (and node (syntax-value node))))
    ;; An explicit ellipsis belongs to this rule. The default is syntax
    ;; imported at the definition site and may be renamed or shadowed.
    (and (name-p name) (not (member name (transformer-literals macro)))
         (if (transformer-dots macro)
             (eq name (transformer-dots macro))
             (eq (resolved name (transformer-environment macro)) (identifier "..."))))))

(defun match-rule (macro pattern use env)
  ;; A variable under N ellipses holds an N-level tree of repetitions.
  ;; Preserve an empty row too, so (() (1 2)) can round-trip exactly.
  (let ((literals (transformer-literals macro))
        (definition (transformer-environment macro)))
    (labels ((miss () (throw 'mismatch nil))
             (wild (name) (and (name-p name) (eq (resolved name definition) (identifier "_"))))
             (match-one (p input)
               (let ((x (syntax-value p)) (y (syntax-value input)))
                 (cond
                   ((member x literals)
                    (unless (and (name-p y) (eq (resolved x definition) (resolved y env)))
                      (miss))
                    nil)
                   ((wild x) nil)
                   ((dots-p macro p) (fail p "unexpected pattern ellipsis"))
                   ((name-p x) (list (cons x input)))
                   ((consp x) (match-list x y))
                   ((simple-vector-p x)
                    (unless (simple-vector-p y) (miss))
                    (match-list (coerce x 'list) (coerce y 'list)))
                   (t (unless (equal x y) (miss)) nil))))
             (match-list (ps xs)
               (cond
                 ((null ps) (when xs (miss)) nil)
                 ((syntax-p ps) (match-one ps (if (syntax-p xs) xs (at use xs))))
                 ((and (consp (cdr ps)) (dots-p macro (second ps)))
                  (let* ((sub (first ps)) (suffix (cddr ps))
                         (count (- (pair-count xs) (pair-count suffix)))
                         (names (remove-if (lambda (x) (or (member x literals) (wild x)
                                                          (dots-p macro (at sub x))))
                                           (identifiers-in sub))))
                    (when (minusp count) (miss))
                    (let ((rows (loop repeat count collect (match-one sub (pop xs)))))
                      (append
                       (loop for name in names collect
                         (cons name (repetitions
                                     (loop for row in rows collect (cdr (assoc name row))))))
                       (match-list suffix xs)))))
                 (t
                  (unless (consp xs) (miss))
                  (append (match-one (car ps) (car xs)) (match-list (cdr ps) (cdr xs)))))))
      ;; A successful pattern need not have any variables.
      (catch 'mismatch
        (let ((bindings (match-list (cdr (syntax-value pattern)) (cdr (syntax-value use)))))
          (loop for ((name) . more) on bindings
                when (assoc name more) do (fail pattern "duplicate pattern variable ~A" name))
          (cons t bindings))))))

(defun render-rule (macro template bindings)
  (let ((marks (make-hash-table :test 'eq)))
    (labels ((rename (x)
               (or (gethash x marks)
                   (setf (gethash x marks) (introduced x (transformer-environment macro)))))
             (render (node env escaped)
               (let* ((x (syntax-value node)) (entry (assoc x env)))
                 (cond (entry
                        (when (repetitions-p (cdr entry)) (fail node "missing template ellipsis"))
                        (cdr entry))
                       ((and (not escaped) (consp x) (dots-p macro (car x)))
                        (unless (= (length (proper-items node)) 2)
                          (fail node "invalid ellipsis escape"))
                        (render (second x) env t))
                       ((name-p x) (at node (rename x)))
                       ((consp x)
                        ;; With zero repetitions, (args ... . rest) is
                        ;; simply the rest identifier, already a node.
                        (let ((result (render-list x env escaped)))
                          (if (syntax-p result) result (at node result))))
                       ((simple-vector-p x)
                        (at node (coerce (render-list (coerce x 'list) env escaped) 'simple-vector)))
                       (t node))))
             (repeat-part (node env)
               (let ((columns
                       (loop for name in (identifiers-in node)
                             for value = (cdr (assoc name env))
                             when (repetitions-p value)
                               collect (cons name (repetitions-items value)))))
                 (unless columns (fail node "no repeated variable in template"))
                 (let ((count (length (cdar columns))))
                   (unless (every (lambda (pair) (= (length (cdr pair)) count)) columns)
                     (fail node "inconsistent template repetitions"))
                   (loop repeat count collect
                     (render node
                             (append (loop for pair in columns
                                           collect (cons (car pair) (pop (cdr pair))))
                                     env)
                             nil)))))
             (render-list (items env escaped)
               (cond ((null items) nil)
                     ((syntax-p items)
                      ;; A dotted pattern can capture a whole list. Splice
                      ;; its elements into the template, retaining a syntax
                      ;; node only for a genuinely improper tail.
                      (let* ((tail (render items env escaped))
                             (value (syntax-value tail)))
                        (if (listp value) value tail)))
                     ((and (not escaped) (consp (cdr items)) (dots-p macro (second items)))
                      (append (repeat-part (first items) env)
                              (render-list (cddr items) env nil)))
                     (t (cons (render (car items) env escaped)
                              (render-list (cdr items) env escaped))))))
      (render template bindings nil))))

(defun transform (macro use env)
  (dolist (rule (transformer-rules macro) (fail use "no matching syntax-rules pattern"))
    (destructuring-bind (pattern template) (syntax-value rule)
      (let ((match (match-rule macro pattern use env)))
        (when match (return (render-rule macro template (cdr match))))))))
