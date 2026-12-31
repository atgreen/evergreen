;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; A named let expands to ((letrec ((f (lambda (...) body))) f) ...).
;; Recognize the expanded, hygienic bindings. Reject any body that can
;; retain an iteration, mutate a parameter or invoke an unknown procedure.
(defun loop-primitive (items)
  (let ((head (syntax-value (first items))))
    (and (name-p head) (= (length items) 3)
         (standard-binary head (symbol-name head)))))

(defun loop-safe-p (node name params tail)
  (let ((form (syntax-value node)))
    (cond ((numberp form) t)
          ((name-p form) (member form params))
          ((consp form)
           (let ((head (syntax-value (first form))) (args (cdr form)))
             (cond ((eq head (identifier "if"))
                    (and tail (<= 2 (length args) 3)
                         (loop-safe-p (first args) name params nil)
                         (loop-safe-p (second args) name params t)
                         (or (null (third args))
                             (loop-safe-p (third args) name params t))))
                   ((or (and tail (eq head name) (= (length params) (length args)))
                        (loop-primitive form))
                    (every (lambda (arg) (loop-safe-p arg name params nil)) args))))))))

(defun fixnum-predicate (op x y)
  (let ((yes (gensym)) (done (gensym)) (dst (home)))
    (cond ((equal op "=") (emit :branch-eq x y yes))
          ((equal op "<") (emit :exit-lt x y yes))
          ((equal op ">") (emit :exit-lt y x yes))
          ((equal op "<=") (emit :exit-ge y x yes))
          ((equal op ">=") (emit :exit-ge x y yes)))
    (emit :copy dst (literal +false+))
    (emit :jump done)
    (emit :label yes)
    (emit :copy dst (literal +true+))
    (emit :label done)
    dst))

(defun loop-numeric-result (node form x y)
  (let ((op (symbol-name (syntax-value (first form)))))
    (flet ((general () (numeric-result (loop-primitive form) x y (syntax-location node)))
           (small ()
             (cond ((equal op "+") (result :add x y))
                   ((equal op "-") (result :sub x y))
                   (t (fixnum-predicate op x y)))))
      (if (member op '("*" "/") :test #'equal) (general)
          (guarded-fixnum-operation x y #'small #'general)))))

(defvar *loop-observer* nil)

(defun record-loop (body fn)
  ;; Eligible loops have no free variables. Keep only weak references
  ;; while tracing so compiling a transient program need not retain it.
  (when *loop-observer*
    (setf (gethash fn *loop-observer*) (syntax-location body)))
  (literal fn))

(defun emit-loop (name params body)
  (let ((start (gensym)) (done (gensym)) (answer (home))
        (slots (loop for param in params for i from 0
                     collect (cons param (result :copy i)))))
    (labels ((value (node)
               (let ((form (syntax-value node)))
                 (cond ((numberp form) (literal form))
                       ((name-p form) (cdr (assoc form slots)))
                       (t (loop-numeric-result node form (value (second form))
                                               (value (third form)))))))
             (tail (node)
               (let* ((form (syntax-value node))
                      (head (and (consp form) (syntax-value (car form)))))
                 (cond
                   ((eq head (identifier "if"))
                    (let ((other (gensym)))
                      (emit :branch-eq (value (second form)) (literal +false+) other)
                      (tail (third form))
                      (emit :label other)
                      (if (fourth form)
                        (tail (fourth form))
                        (progn (emit :copy answer (literal +unspecified+))
                               (emit :jump done)))))
                   ((eq head name)
                    ;; Snapshot before overwriting any slot, including for
                    ;; permutations like (rotate b a).
                    (let ((args (loop for arg in (cdr form)
                                      collect (result :copy (value arg)))))
                      (loop for slot in slots for arg in args do
                        (emit :copy (cdr slot) arg)))
                    (emit :jump start))
                   (t (emit :copy answer (value node))
                      (emit :jump done))))))
      (emit :label start)
      (emit :poll)
      (tail body)
      (emit :label done)
      answer)))

(defun loop-procedure (name params body)
  ;; A single call can do enough work for promotion. Let the runtime
  ;; import the current iteration into a newly optimized native body.
  (let ((egcl.xc::*helper-osr* (eq *tier* :auto)))
    (record-loop body
                 (compile-body (length params) (lambda () (emit-loop name params body))))))

(defun internal-loop (name formals forms)
  ;; The caller proved no SET! targets this local procedure. Only a
  ;; direct tail call may refer to it in the body.
  (when (and (null (last-tail formals)) (= 1 (length forms)))
    (let* ((body (car forms)) (params (mapcar #'variable-name formals)))
      (labels ((recursive-p (node)
                 (let ((form (syntax-value node)))
                   (when (consp form)
                     (or (eq (syntax-value (first form)) name)
                         (and (eq (syntax-value (first form)) (identifier "if"))
                              (some #'recursive-p (cddr form))))))))
        (when (and (loop-safe-p body name params t) (recursive-p body))
          (loop-procedure name params body))))))

(defun numeric-loop (head args next)
  (when (and (eq (syntax-value (first head)) (identifier "letrec"))
             (= (length head) 3))
    (let* ((bindings (syntax-value (second head)))
           (binding (and (= 1 (length bindings)) (syntax-value (car bindings))))
           (name (and binding (syntax-value (first binding))))
           (fn (and binding (syntax-value (second binding)))))
      (when (and (eq name (syntax-value (third head))) (consp fn)
                 (eq (syntax-value (first fn)) (identifier "lambda")) (= 3 (length fn)))
        (let ((formals (syntax-value (second fn))) (body (third fn)))
          (when (and (null (last-tail formals)) (= (length formals) (length args)))
            (let ((params (mapcar #'variable-name formals)) (key (gensym)))
              (when (loop-safe-p body name params t)
                (push (cons key (loop-procedure name params body)) (builder-locals *body*))
                ;; Initializers are ordinary expressions and can still suspend.
                (application args next (list key))))))))))
