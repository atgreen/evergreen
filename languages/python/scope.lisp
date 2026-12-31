;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Python decides whether a name is local by looking at the whole block
;;; first. An assignment anywhere in a function makes the name local
;;; throughout, even before the assignment runs. This pass records, for
;;; every function, class and comprehension, which names are local,
;;; which are shared with inner functions (cells), which come from an
;;; enclosing function (free) and which are global.

(defstruct scope
  kind node parent
  (bound (make-hash-table :test 'equal))      ; names bound in this block
  (globals (make-hash-table :test 'equal))    ; declared global
  (nonlocals (make-hash-table :test 'equal))  ; declared nonlocal
  (used (make-hash-table :test 'equal))       ; names read or written
  (cells (make-hash-table :test 'equal))      ; locals captured by inner scopes
  (frees (make-hash-table :test 'equal))      ; names from enclosing functions
  (deleted (make-hash-table :test 'equal))
  children
  (boxed nil)        ; every local lives in a cell (try, with, class bodies)
  (uses-super nil)
  (generator nil))

(defvar *scopes*)   ; AST node -> scope
(defvar *current*)  ; the scope being visited

(defun node-scope (node) (gethash node *scopes*))

(defun scope-fail (node message &rest args)
  (let ((loc (second node)))
    (apply #'syntax-fail (car loc) (cdr loc) message args)))

(defun analyze-module (statements)
  (let ((scope (make-scope :kind :module :node statements)))
    (setf (gethash statements *scopes*) scope)
    (let ((*current* scope)) (mapc #'visit-statement statements))
    (resolve scope)
    scope))

(defun bind (name &optional node)
  (declare (ignore node))
  (setf (gethash name (scope-bound *current*)) t
        (gethash name (scope-used *current*)) t))

(defun use (name) (setf (gethash name (scope-used *current*)) t))

(defun visit-target (node)
  (case (car node)
    (:name (bind (third node) node))
    ((:tuple :list) (mapc #'visit-target (third node)))
    (:starred (visit-target (third node)))
    (:attr (visit-expression (third node)))
    (:subscript (visit-expression (third node)) (visit-expression (fourth node)))
    (otherwise (visit-expression node))))

(defun visit-statements (statements) (mapc #'visit-statement statements))

(defun declare-name (node name table other)
  (when (gethash name (scope-used *current*))
    (scope-fail node "name '~A' is used prior to ~A declaration" name
                (if (eq table (scope-globals *current*)) "global" "nonlocal")))
  (when (gethash name other)
    (scope-fail node "name '~A' is nonlocal and global" name))
  (setf (gethash name table) t))

(defun visit-statement (node)
  (destructuring-bind (kind loc &rest fields) node
    (declare (ignore loc))
    (ecase kind
      (:expr (visit-expression (first fields)))
      (:assign (visit-expression (second fields)) (mapc #'visit-target (first fields)))
      (:augassign (visit-expression (third fields))
       (let ((target (first fields)))
         (if (eq (car target) :name) (bind (third target)) (visit-target target))))
      (:annassign (when (third fields) (visit-expression (third fields)))
       (visit-target (first fields)))
      ((:pass :break :continue))
      (:return (when (eq (scope-kind *current*) :module) (scope-fail node "'return' outside function"))
       (when (eq (scope-kind *current*) :class) (scope-fail node "'return' outside function"))
       (when (first fields) (visit-expression (first fields))))
      (:global (dolist (name (first fields))
                 (when (eq (scope-kind *current*) :function)
                   (when (gethash name (scope-bound *current*))
                     (scope-fail node "name '~A' is assigned to before global declaration" name)))
                 (declare-name node name (scope-globals *current*) (scope-nonlocals *current*))))
      (:nonlocal
       (when (eq (scope-kind *current*) :module) (scope-fail node "nonlocal declaration not allowed at module level"))
       (dolist (name (first fields))
         (when (gethash name (scope-bound *current*))
           (scope-fail node "name '~A' is assigned to before nonlocal declaration" name))
         (declare-name node name (scope-nonlocals *current*) (scope-globals *current*))))
      (:del (dolist (target (first fields))
              (when (eq (car target) :name)
                (setf (gethash (third target) (scope-deleted *current*)) t))
              (visit-target target)))
      (:assert (visit-expression (first fields)) (when (second fields) (visit-expression (second fields))))
      (:raise (when (first fields) (visit-expression (first fields)))
       (when (second fields) (visit-expression (second fields))))
      (:if (visit-expression (first fields)) (visit-statements (second fields)) (visit-statements (third fields)))
      (:while (visit-expression (first fields)) (visit-statements (second fields)) (visit-statements (third fields)))
      (:for (visit-expression (second fields)) (visit-target (first fields))
       (visit-statements (third fields)) (visit-statements (fourth fields)))
      (:try (setf (scope-boxed *current*) t)
       (visit-statements (first fields))
       (dolist (handler (second fields))
         (destructuring-bind (hloc type name body) handler
           (declare (ignore hloc))
           (when type (visit-expression type))
           (when name (bind name) (setf (gethash name (scope-deleted *current*)) t))
           (visit-statements body)))
       (visit-statements (third fields)) (visit-statements (fourth fields)))
      (:with (setf (scope-boxed *current*) t)
       (dolist (item (first fields))
         (visit-expression (car item))
         (when (cdr item) (visit-target (cdr item))))
       (visit-statements (second fields)))
      (:import (dolist (entry (first fields))
                 (bind (or (cdr entry) (subseq (car entry) 0 (position #\. (car entry)))))))
      (:from (if (eq (second fields) :all)
                 (unless (eq (scope-kind *current*) :module)
                   (scope-fail node "import * only allowed at module level"))
                 (dolist (entry (second fields)) (bind (or (cdr entry) (car entry))))))
      (:def (destructuring-bind (name params body decorators &optional async) fields
              (mapc #'visit-expression decorators)
              (visit-parameter-defaults params)
              (bind name)
              (new-scope :function node
                         (lambda ()
                           ;; A coroutine suspends like a generator.
                           (when async
                             (setf (scope-generator *current*) t (scope-boxed *current*) t))
                           (dolist (p params) (bind (second p)))
                           (visit-statements body)))))
      (:class (destructuring-bind (name bases body decorators) fields
                (mapc #'visit-expression decorators)
                (dolist (arg bases) (visit-expression (car (last arg))))
                (bind name)
                (new-scope :class node (lambda () (visit-statements body))))))))

(defun visit-parameter-defaults (params)
  (dolist (p params) (when (third p) (visit-expression (third p)))))

(defun new-scope (kind node thunk)
  (let ((scope (make-scope :kind kind :node node :parent *current*)))
    (setf (gethash node *scopes*) scope)
    (push scope (scope-children *current*))
    (let ((*current* scope)) (funcall thunk))
    scope))

(defun visit-expressions (nodes) (mapc #'visit-expression nodes))

(defun visit-expression (node)
  (when (null node) (return-from visit-expression))
  (destructuring-bind (kind loc &rest fields) node
    (declare (ignore loc))
    (case kind
      (:const)
      (:name (use (first fields))
       (when (string= (first fields) "super") (setf (scope-uses-super *current*) t)))
      ((:binop) (visit-expression (second fields)) (visit-expression (third fields)))
      (:unary (visit-expression (second fields)))
      (:boolop (visit-expression (second fields)) (visit-expression (third fields)))
      (:compare (visit-expression (first fields)) (mapc (lambda (c) (visit-expression (cdr c))) (second fields)))
      (:call (visit-expression (first fields))
       (dolist (arg (second fields)) (visit-expression (car (last arg)))))
      (:attr (visit-expression (first fields)))
      (:subscript (visit-expression (first fields)) (visit-expression (second fields)))
      (:slice (visit-expressions fields))
      ((:tuple :list :set) (visit-expressions (first fields)))
      (:dict (dolist (entry (first fields))
               (if (eq (car entry) :double-star) (visit-expression (cdr entry))
                   (progn (visit-expression (car entry)) (visit-expression (cdr entry))))))
      (:starred (visit-expression (first fields)))
      (:ifexp (visit-expressions fields))
      (:lambda (visit-parameter-defaults (first fields))
       (new-scope :function node (lambda ()
                                   (dolist (p (first fields)) (bind (second p)))
                                   (visit-expression (second fields)))))
      ((:listcomp :setcomp :genexp)
       (visit-comprehension node (second fields) (list (first fields))))
      (:dictcomp (visit-comprehension node (third fields) (list (first fields) (second fields))))
      (:fstring (dolist (part (first fields))
                  (when (consp part)
                    (visit-expression (first part))
                    (dolist (s (third part)) (when (consp s) (visit-expression (first s)))))))
      ((:yield :yield-from :await)
       (unless (eq (scope-kind *current*) :function)
         (scope-fail node "'yield' outside function"))
       ;; Generator locals live in cells so a resumed body sees them.
       (setf (scope-generator *current*) t (scope-boxed *current*) t)
       (when (first fields) (visit-expression (first fields))))
      (:walrus
       (visit-expression (second fields))
       ;; In a comprehension the name belongs to the enclosing function.
       (let ((target *current*))
         (loop while (eq (scope-kind target) :comprehension) do (setf target (scope-parent target)))
         (when (eq (scope-kind target) :class)
           (scope-fail node "assignment expression within a comprehension cannot be used in a class body"))
         (let ((*current* target)) (bind (first fields)))
         (unless (eq target *current*)
           (if (eq (scope-kind target) :module)
               (setf (gethash (first fields) (scope-globals *current*)) t)
               (setf (gethash (first fields) (scope-nonlocals *current*)) t))
           (use (first fields)))))
      (t (error "unknown expression ~S" kind)))))

(defun visit-comprehension (node generators elements)
  ;; The first iterable is evaluated in the enclosing scope. Everything
  ;; else runs in a new function scope, as in CPython.
  (visit-expression (second (first generators)))
  (new-scope :comprehension node
             (lambda ()
               ;; A generator expression is a lazy state machine.
               (when (eq (car node) :genexp)
                 (setf (scope-generator *current*) t (scope-boxed *current*) t))
               (loop for (target iter ifs) in generators for first = t then nil do
                 (unless first (visit-expression iter))
                 (visit-target target)
                 (visit-expressions ifs))
               (visit-expressions elements))))

;;; Resolution

(defun function-like-p (scope) (member (scope-kind scope) '(:function :comprehension)))

(defun enclosing-binding (scope name)
  "The nearest enclosing function scope that binds NAME, skipping classes."
  (loop for s = (scope-parent scope) then (scope-parent s)
        while s
        do (case (scope-kind s)
             (:module (return nil))
             (:class)
             (t (cond ((gethash name (scope-globals s)) (return nil))
                      ((and (gethash name (scope-bound s)) (not (gethash name (scope-nonlocals s))))
                       (return s))
                      ((gethash name (scope-nonlocals s))
                       (return (enclosing-binding s name))))))))

(defun resolve (scope)
  ;; Implicit __class__ for zero argument super() in methods.
  (when (and (eq (scope-kind scope) :function) (scope-uses-super scope)
             (scope-parent scope) (eq (scope-kind (scope-parent scope)) :class))
    (use-in scope "__class__"))
  (when (and (eq (scope-kind scope) :class))
    (setf (gethash "__class__" (scope-cells scope)) t))
  (when (function-like-p scope)
    (loop for name being the hash-keys of (scope-nonlocals scope) do
      (let ((owner (enclosing-binding scope name)))
        (unless owner
          (scope-fail (if (consp (scope-node scope)) (scope-node scope) (list :x (cons 1 1)))
                      "no binding for nonlocal '~A' found" name))
        (mark-free scope owner name)))
    (loop for name being the hash-keys of (scope-used scope) do
      (unless (or (local-p scope name) (gethash name (scope-globals scope))
                  (gethash name (scope-nonlocals scope)))
        (let ((owner (enclosing-binding scope name)))
          (when owner (mark-free scope owner name)))))
    (when (gethash "__class__" (scope-used scope))
      (let ((owner (loop for s = (scope-parent scope) then (scope-parent s)
                         while s when (eq (scope-kind s) :class) return s)))
        (when owner (mark-free scope owner "__class__")))))
  (when (eq (scope-kind scope) :class)
    (loop for name being the hash-keys of (scope-used scope) do
      (unless (or (gethash name (scope-bound scope)) (gethash name (scope-globals scope)))
        (let ((owner (enclosing-binding scope name)))
          (when owner (mark-free scope owner name))))))
  (mapc #'resolve (reverse (scope-children scope))))

(defun use-in (scope name)
  (setf (gethash name (scope-used scope)) t))

(defun local-p (scope name)
  (and (gethash name (scope-bound scope))
       (not (gethash name (scope-globals scope)))
       (not (gethash name (scope-nonlocals scope)))))

(defun mark-free (scope owner name)
  (setf (gethash name (scope-frees scope)) t
        (gethash name (scope-cells owner)) t)
  ;; Intermediate functions forward the cell without binding it.
  (loop for s = (scope-parent scope) then (scope-parent s)
        until (eq s owner)
        do (when (function-like-p s) (setf (gethash name (scope-frees s)) t))))

(defun name-kind (scope name)
  "One of :LOCAL, :CELL, :FREE, :GLOBAL, :CLASS-LOCAL or :CLASS-FREE."
  (ecase (scope-kind scope)
    (:module :global)
    (:class
     (cond ((gethash name (scope-globals scope)) :global)
           ((gethash name (scope-nonlocals scope)) :free)
           ((gethash name (scope-bound scope)) :class-local)
           ((gethash name (scope-frees scope)) :free)
           (t :global)))
    ((:function :comprehension)
     (cond ((gethash name (scope-globals scope)) :global)
           ((gethash name (scope-nonlocals scope)) :free)
           ((gethash name (scope-bound scope))
            (if (or (gethash name (scope-cells scope)) (scope-boxed scope)) :cell :local))
           ((gethash name (scope-frees scope)) :free)
           (t :global)))))

;;; Which generators compile to a native state machine. The body may
;;; suspend only where no other temporary value is live: a yield that is
;;; a whole statement or the value of an assignment. Loop iterators and
;;; the state of try and with are kept in hidden cells. Other generators
;;; run on their own thread.

(defparameter +nested-scopes+ '(:def :lambda :class :listcomp :setcomp :dictcomp :genexp))

(defun contains-yield-p (x)
  (and (consp x)
       (cond ((member (car x) '(:yield :yield-from :await)) t)
             ((member (car x) +nested-scopes+) nil)
             (t (or (contains-yield-p (car x)) (contains-yield-p (cdr x)))))))

(defun yield-node-p (x) (and (consp x) (member (car x) '(:yield :yield-from :await))))

(defun simple-yield-statement-p (node)
  (destructuring-bind (kind loc &rest fields) node
    (declare (ignore loc))
    (case kind
      (:expr (let ((value (first fields)))
               (if (yield-node-p value) (not (contains-yield-p (cdr value))) (not (contains-yield-p value)))))
      (:assign (let ((value (second fields)))
                 (and (notany #'contains-yield-p (first fields))
                      (if (yield-node-p value) (not (contains-yield-p (cdr value)))
                          (not (contains-yield-p value))))))
      (:try (destructuring-bind (body handlers orelse final) fields
              (and (simple-yield-body-p body) (simple-yield-body-p orelse) (simple-yield-body-p final)
                   (every (lambda (h) (and (not (contains-yield-p (second h))) (simple-yield-body-p (fourth h))))
                          handlers))))
      (:with (destructuring-bind (items body) fields
               (and (notany #'contains-yield-p items) (simple-yield-body-p body))))
      (:if (destructuring-bind (test body orelse) fields
             (and (not (contains-yield-p test)) (simple-yield-body-p body) (simple-yield-body-p orelse))))
      (:while (destructuring-bind (test body orelse) fields
                (and (not (contains-yield-p test)) (simple-yield-body-p body) (simple-yield-body-p orelse))))
      (:for (destructuring-bind (target iter body orelse) fields
              (and (not (contains-yield-p target)) (not (contains-yield-p iter))
                   (simple-yield-body-p body) (simple-yield-body-p orelse))))
      (t (not (contains-yield-p node))))))

(defun simple-yield-body-p (statements) (every #'simple-yield-statement-p statements))

(defun yielding-handler-p (x)
  "True when X has a try or with that can suspend."
  (and (consp x)
       (cond ((member (car x) +nested-scopes+) nil)
             ((member (car x) '(:try :with)) (or (contains-yield-p x) (yielding-handler-p (cdr x))))
             (t (or (yielding-handler-p (car x)) (yielding-handler-p (cdr x)))))))

(defun contains-yield-from-p (x)
  (and (consp x)
       (cond ((member (car x) '(:yield-from :await)) t)
             ((member (car x) +nested-scopes+) nil)
             (t (or (contains-yield-from-p (car x)) (contains-yield-from-p (cdr x)))))))

(defun contains-plain-yield-p (x)
  "True when X yields values itself, which makes an async def an async generator."
  (and (consp x)
       (cond ((member (car x) '(:yield :yield-from)) t)
             ((member (car x) +nested-scopes+) nil)
             (t (or (contains-plain-yield-p (car x)) (contains-plain-yield-p (cdr x)))))))
