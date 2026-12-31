;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defun template-vector (items)
  (coerce items 'simple-vector))

(defun expand-quasiquote (node args env)
  ;; Only a comma that cancels the outermost backquote is executable.
  ;; Keep all other markers as data and adjust depth for their operands.
  (labels ((quoted (form)
             (at form (list (at form (identifier "quote")) form)))
           (operand (form)
             (let ((items (proper-items form)))
               (unless (= (length items) 2) (fail form "expected one template operand"))
               (second items)))
           (marker (items)
             (when (consp items)
               (let ((head (syntax-value (car items))))
                 (when (name-p head)
                   ;; R5RS exports quasiquote without separate comma
                   ;; keywords. Recognize them here unless shadowed.
                   (let ((binding (resolved head env)))
                     (if (and (eq binding :unavailable)
                              (member head (list (identifier "unquote")
                                                 (identifier "unquote-splicing"))))
                         head binding))))))
           (items-form (form items depth vector)
             (cond
               ((null items) (quoted (at form nil)))
               ((syntax-p items) (walk items depth))
               (t
                (let* ((first (car items))
                       (op (and (= depth 1) (marker (syntax-value first))))
                       (rest (if vector
                                 (items-form form (cdr items) depth t)
                                 (walk (if (syntax-p (cdr items)) (cdr items)
                                           (at form (cdr items))) depth))))
                  ;; R6RS also permits several comma operands in element
                  ;; position. Nest the constructors in source order.
                  (if (member op (list (identifier "unquote") (identifier "unquote-splicing")))
                      (let ((operands (cdr (proper-items first)))
                            (combine (if (eq op (identifier "unquote")) #'cons #'append)))
                        (dolist (expr (reverse operands) rest)
                          (setf rest (call-at first combine (expand-form expr env) rest))))
                      (call-at first #'cons (walk first depth) rest))))))
           (walk (form depth)
             (let* ((value (syntax-value form)) (op (marker value)))
               (cond
                 ((simple-vector-p value)
                  (call-at form #'template-vector (items-form form (coerce value 'list) depth t)))
                 ((atom value) (quoted form))
                 ((and (= depth 1) (eq op (identifier "unquote")))
                  (expand-form (operand form) env))
                 ((and (= depth 1) (eq op (identifier "unquote-splicing")))
                  (fail form "splice requires a list or vector element"))
                 ((eq op (identifier "quasiquote"))
                  (call-at form #'list (quoted (first value)) (walk (operand form) (1+ depth))))
                 ((member op (list (identifier "unquote") (identifier "unquote-splicing")))
                  (call-at form #'cons (quoted (first value))
                           (items-form form (cdr value) (1- depth) t)))
                 (t (items-form form value depth nil))))))
    (unless (= (length args) 1) (fail node "expected one quasiquote template"))
    (walk (first args) 1)))
