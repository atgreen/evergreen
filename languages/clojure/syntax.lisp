;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun clojure-name (text)
  (intern text :evergreen.clojure.names))

(defun prefixed-form (where name arg)
  (form (list (form (clojure-name name) where) arg) where))

(defun template-name (name fresh)
  (let* ((text (symbol-name name)) (length (length text)))
    (cond ((and (> length 1) (find #\/ text)) name)
          ((and (plusp length) (char= #\# (char text (1- length))))
           (or (gethash name fresh)
               (setf (gethash name fresh)
                     (gensym (concatenate 'string (subseq text 0 (1- length)) "__")))))
          ((member text '("if" "do" "def" "quote" "recur" "throw" "try" "var"
                          "new" "set!" "let*" "fn*" "loop*" ".") :test #'equal)
           name)
          ((gethash (qualify text) *vars*) (clojure-name (qualify text)))
          (t
           (let ((core (concatenate 'string "clojure.core/" text)))
             (clojure-name
              (if (or (gethash core *vars*)
                      (member text '("let" "loop" "fn" "defn" "lazy-seq" "defmacro")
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
