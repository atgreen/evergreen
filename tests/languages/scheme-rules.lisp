;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(load "languages/core.lisp")
(load "languages/scheme/reader.lisp")
(load "languages/scheme/compiler.lisp")
(load "languages/scheme/rules.lisp")
(in-package :evergreen.scheme)

(defun parse-one (string)
  (with-input-from-string (in string)
    (read-form (make-source :stream in :name "patterns.scm"))))

(defun apply-rule (rule use &optional definition environment)
  (transform (parse-transformer (parse-one rule) definition) (parse-one use) environment))

(defun check (rule use expected)
  (let ((actual (datum (apply-rule rule use))))
    (assert (equalp actual (datum (parse-one expected))))))

(check "(syntax-rules () ((_ ((a ...) ...)) (list (list a ...) ...)))"
       "(m ((1 2) () (3)))" "(list (list 1 2) (list) (list 3))")
(check "(syntax-rules () ((_ (a b) ... x . rest) (x (a ...) (b ...) rest)))"
       "(m (1 2) (3 4) 5 . 6)" "(5 (1 3) (2 4) 6)")
(check "(syntax-rules dots () ((_ #(x dots)) #(x dots)))"
       "(m #(1 2 3))" "#(1 2 3)")
(check "(syntax-rules () ((_ x) (... (x ...))))" "(m 3)" "(3 ...)")
(check "(syntax-rules (k) ((_ k ...) #t) ((_ . _) #f))" "(m)" "#t")
(check "(syntax-rules (k) ((_ k ...) #t) ((_ . _) #f))" "(m k j)" "#f")

(let ((frame (make-hash-table :test 'eq)))
  (setf (gethash (identifier "k") frame) (gensym))
  (assert (eq +false+ (syntax-value
                       (apply-rule "(syntax-rules (k) ((_ k) #t) ((_ _) #f))"
                                   "(m k)" nil (list frame))))))

(let* ((rule "(syntax-rules () ((_ x) (x temp temp)))")
       (a (mapcar #'syntax-value (syntax-value (apply-rule rule "(m temp)"))))
       (b (mapcar #'syntax-value (syntax-value (apply-rule rule "(m temp)")))))
  (assert (eq (first a) (identifier "temp")))
  (assert (not (eq (first a) (second a))))
  (assert (eq (second a) (third a)))
  (assert (not (eq (second a) (second b)))))
(write-line "Scheme syntax-rules matching, hygiene marks and repetitions passed.")
