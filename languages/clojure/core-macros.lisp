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

(defun install-core-macros ()
  (flet ((register (name expander)
           (let ((key (concatenate 'string "clojure.core/" name))
                 (fn (lambda (form env &rest args)
                       (declare (ignore form env))
                       (apply expander args))))
             (setf (gethash key *vars*) (list fn key (map-literal (keyword-name "macro") :true))
                   (gethash key *macros*) fn))))
    (register "and" (lambda (&rest args) (expand-logic t args)))
    (register "or" (lambda (&rest args) (expand-logic nil args)))
    (register "cond" #'expand-cond)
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
    (register "some->" (lambda (value &rest steps)
                         (expand-guarded-thread "clojure.core/->" nil value steps)))
    (register "some->>" (lambda (value &rest steps)
                          (expand-guarded-thread "clojure.core/->>" nil value steps)))
    (register "cond->" (lambda (value &rest steps)
                         (expand-guarded-thread "clojure.core/->" t value steps)))
    (register "cond->>" (lambda (value &rest steps)
                          (expand-guarded-thread "clojure.core/->>" t value steps)))))
