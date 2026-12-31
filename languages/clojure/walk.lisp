;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(defun collection-p (x)
  (or (seq-p x) (pvec-p x) (pmap-p x)))

(defun empty-like (x)
  (cond ((pvec-p x) (with-meta (make-vec) (metadata x)))
        ((seq-p x) (with-meta :empty (metadata x)))
        ((record-type-of x) (error "record does not support empty"))
        ((pmap-p x)
         (let ((root (pmap-root x)))
           (pmap 0 (when (ordered-p root) (ordered (ordered-compare root) nil))
                 (pmap-set-p x) (metadata x))))))

(defun ident-p (x)
  (or (name-p x) (keyword-value-p x)))

(defun inferred-separator (text)
  ;; A lone slash names the division function.
  (and (> (length text) 1) (position #\/ text)))

(defun name-separator (x)
  (get (original-name x) 'name-separator (inferred-separator (symbol-name x))))

;; Most names can be interned by spelling. The two-argument constructors
;; can put the separator elsewhere or omit it, even when a slash is
;; present. Intern these exceptions by both spelling and boundary.
(defvar *explicit-names* (make-hash-table :test 'equal))
(defvar *explicit-name-lock* (egcl-thread:make-mutex :name "egclj explicit identifiers"))

(defun intern-name (keyword-p text separator)
  (if (eql separator (inferred-separator text))
      (if keyword-p (keyword-name text) (clojure-name text))
      (let ((key (list keyword-p text separator)))
        (egcl-thread:with-mutex (*explicit-name-lock*)
          (or (gethash key *explicit-names*)
              (let ((name (make-symbol text)))
                (setf (get name 'explicit-keyword) keyword-p
                      (get name 'name-separator) separator
                      (gethash key *explicit-names*) name)))))))

(defun identifier-test (kind qualified)
  (lambda (x)
    (if (and (funcall kind x)
             (eq qualified (not (null (name-separator x)))))
        :true :false)))

(defun unqualified-name (x)
  (cond ((stringp x) x)
        ((ident-p x)
         (let ((text (symbol-name x)) (slash (name-separator x)))
           (if slash (subseq text (1+ slash)) text)))
        (t (error "expected a string, symbol or keyword"))))

(defun name-namespace (x)
  (unless (ident-p x) (error "expected a symbol or keyword"))
  (let ((slash (name-separator x)))
    (when slash (subseq (symbol-name x) 0 slash))))

(defun make-name (keyword-p x &optional (local nil supplied))
  (when (and keyword-p supplied
             (not (and (or (null x) (stringp x)) (stringp local))))
    (error "keyword requires a string name and a string or nil namespace"))
  (cond (supplied
         (intern-name keyword-p (if x (concatenate 'string x "/" local) local)
                      (and x (length x))))
        ((stringp x) (if keyword-p (keyword-name x) (clojure-name x)))
        ((ident-p x) (intern-name keyword-p (symbol-name x) (name-separator x)))
        ((and (not keyword-p) (consp x)) (clojure-name (second x)))
        (keyword-p nil)
        (t (error "expected a symbol name"))))

(defvar *generated-id* 0)
(defvar *generated-id-lock* (egcl-thread:make-mutex :name "egclj generated symbols"))

(defun generate-name (&optional (prefix "G__"))
  ;; Clojure symbols compare by name, including names created by gensym.
  (let ((id (egcl-thread:with-mutex (*generated-id-lock*) (incf *generated-id*))))
    (clojure-name (str prefix id))))

(defun collection-procedures (bind)
  (funcall bind "coll?" (lambda (x) (if (collection-p x) :true :false)))
  (funcall bind "number?" (lambda (x) (if (numeric-value-p x) :true :false)))
  (funcall bind "string?" (lambda (x) (if (stringp x) :true :false)))
  (funcall bind "vector?" (lambda (x) (if (pvec-p x) :true :false)))
  (funcall bind "empty" #'empty-like)
  (funcall bind "ident?" (lambda (x) (if (ident-p x) :true :false)))
  (funcall bind "simple-ident?" (identifier-test #'ident-p nil))
  (funcall bind "qualified-ident?" (identifier-test #'ident-p t))
  (funcall bind "simple-keyword?" (identifier-test #'keyword-value-p nil))
  (funcall bind "qualified-keyword?" (identifier-test #'keyword-value-p t))
  (funcall bind "simple-symbol?" (identifier-test #'name-p nil))
  (funcall bind "qualified-symbol?" (identifier-test #'name-p t))
  (funcall bind "name" #'unqualified-name)
  (funcall bind "namespace" #'name-namespace)
  (funcall bind "gensym" #'generate-name)
  (funcall bind "symbol" (lambda (x &rest args)
                           (if (and (null args) (name-p x)) x (apply #'make-name nil x args))))
  (funcall bind "keyword" (lambda (x &rest args) (apply #'make-name t x args))))

(defun walk-level (inner outer x)
  ;; Map entries travel through inner as key/value vectors. Records keep
  ;; their type by updating the existing record rather than starting empty.
  (let ((value
          (cond ((seq-p x)
                 (with-meta
                     (persistent-list
                      (loop for s = (as-seq x) then (seq-next s) while s
                            collect (funcall (call-target inner) (seq-head s))))
                   (metadata x)))
                ((collection-p x)
                 (let ((start (if (record-type-of x) x (empty-like x))))
                   (seq-into start (map-xf inner) x)))
                (t x))))
    (funcall (call-target outer) value)))

(defun prewalk (fn x)
  (walk-level (lambda (item) (prewalk fn item)) #'identity (funcall (call-target fn) x)))

(defun postwalk (fn x)
  (walk-level (lambda (item) (postwalk fn item)) fn x))

(defun convert-keys (x keyword-p)
  (postwalk
   (lambda (item)
     (if (and (pmap-p item) (not (pmap-set-p item)))
         (let ((out (map-literal)))
           (each-entry item
             (lambda (k v)
               (let ((key (cond ((and keyword-p (stringp k)) (keyword-name k))
                                ((and (not keyword-p) (keyword-value-p k)) (unqualified-name k))
                                (t k))))
                 (setf out (put out key v)))))
           out)
         item))
   x))

(defun show-walk (x)
  (print-values (list "Walked: ") nil nil)
  (print-values (list x) t t)
  x)

(defun walk-procedures (bind)
  (funcall bind "walk" #'walk-level)
  (funcall bind "prewalk" #'prewalk)
  (funcall bind "postwalk" #'postwalk)
  (funcall bind "prewalk-replace" (lambda (m x) (prewalk (lambda (v) (lookup m v v)) x)))
  (funcall bind "postwalk-replace" (lambda (m x) (postwalk (lambda (v) (lookup m v v)) x)))
  (funcall bind "keywordize-keys" (lambda (x) (convert-keys x t)))
  (funcall bind "stringify-keys" (lambda (x) (convert-keys x nil)))
  (funcall bind "prewalk-demo" (lambda (x) (prewalk #'show-walk x)))
  (funcall bind "postwalk-demo" (lambda (x) (postwalk #'show-walk x)))
  (funcall bind "macroexpand-all" (lambda (x) (prewalk #'expand-data x))))
