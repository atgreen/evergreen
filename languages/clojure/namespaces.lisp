;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

;; Aliases and referred names are local to one namespace. Keep fully
;; qualified Var names as destinations so redefinitions remain visible.
(defstruct (namespace-ref (:constructor namespace-ref (name))) name)
(defstruct (imports (:constructor imports (identity core-p))) identity core-p aliases refers)
(defvar *namespaces*)
(defvar *ns-var* (list nil "clojure.core/*ns*"
                       (map-literal (keyword-name "dynamic") :true)))
(defvar *source-root* "")
(defvar *loading* nil)

(defun make-imports (name &optional (core-p t))
  (imports (namespace-ref (clojure-name name)) core-p))

(defun find-namespace (symbol)
  (unless (name-p symbol) (error "expected a namespace symbol"))
  (let ((links (gethash (symbol-name symbol) *namespaces*)))
    (and links (imports-identity links))))

(defun require-namespace (x)
  (if (namespace-ref-p x) x (or (find-namespace x) (error "unknown namespace"))))

(defvar *intern-lock* (egcl-thread:make-mutex :name "egclj namespace creation"))

(defun create-namespace (symbol)
  (unless (name-p symbol) (error "create-ns expects a symbol"))
  (let ((name (symbol-name symbol)))
    (egcl-thread:with-mutex (*intern-lock*)
      (imports-identity (or (gethash name *namespaces*)
                            (setf (gethash name *namespaces*) (make-imports name nil)))))))

(defun intern-var (ns symbol &optional (value nil supplied))
  (unless (and (name-p symbol) (null (name-namespace symbol)))
    (error "intern expects an unqualified symbol"))
  (let* ((owner (namespace-ref-name (require-namespace ns)))
         (key (concatenate 'string (symbol-name owner) "/" (symbol-name symbol)))
         (tags (metadata symbol))
         (cell (egcl-thread:with-mutex (*intern-lock*)
                 (or (gethash key *vars*)
                     (setf (gethash key *vars*) (list (unbound-root key) key nil))))))
    ;; Root validators and watchers may call intern themselves.
    (when supplied (update-root cell value))
    (when tags
      (unless (cddr cell) (setf (cddr cell) (list nil)))
      (setf (third cell) tags))
    cell))

(defun protocol-interface-cell (name)
  ;; Resolve dotted interface names against loaded namespaces only. A
  ;; failed load cannot leave an interface behind in the class registry.
  (let ((dot (position #\. name :from-end t)))
    (when dot
      (let ((prefix (subseq name 0 dot)) (local (subseq name (1+ dot))))
        (maphash
         (lambda (ns imports)
           (declare (ignore imports))
           (when (equal prefix (substitute #\_ #\- ns))
             (let* ((value (car (find-var-cell (concatenate 'string ns "/" local))))
                    (interface (cond ((protocol-p value) (protocol-interface value))
                                     ((and (native-class-p value)
                                           (native-class-declaration value)) value))))
               (when (and interface (equal name (native-class-name interface)))
                 (return-from protocol-interface-cell (list interface name))))))
         *namespaces*)))))

(defun resolve-name (name)
  (let* ((links (gethash *namespace* *namespaces*))
         (slash (and (> (length name) 1) (position #\/ name))))
    (cond (slash
           (let ((alias (and links (assoc (subseq name 0 slash) (imports-aliases links)
                                          :test #'equal))))
             (if alias (concatenate 'string (cdr alias) (subseq name slash)) name)))
          (t (or (and links (cdr (assoc name (imports-refers links) :test #'equal)))
                 (qualify name))))))

(defun map-namespace-alias (prefix where)
  (if prefix
      (let ((links (gethash *namespace* *namespaces*)))
        (or (and links (cdr (assoc (symbol-name prefix) (imports-aliases links) :test #'equal)))
            (error "~A: unknown map namespace alias ~A" where prefix)))
      *namespace*))

(defun namespace-keyword (text where)
  (let* ((slash (position #\/ text :start 2))
         (links (gethash *namespace* *namespaces*))
         (name (if slash (subseq text (1+ slash)) (subseq text 2)))
         (prefix (if slash
                     (and links (cdr (assoc (subseq text 2 slash) (imports-aliases links)
                                            :test #'equal)))
                     *namespace*)))
    (unless (and prefix (plusp (length name)) (not (find #\/ name)))
      (error "~A: invalid namespace keyword ~A" where text))
    (keyword-name (concatenate 'string prefix "/" name))))

(defun public-var-p (cell)
  (and cell (not (eq :true (lookup (third cell) (keyword-name "private"))))))

(defun check-visibility (node cell)
  (unless (or (public-var-p cell)
              (eql 0 (search (concatenate 'string *namespace* "/") (second cell))))
    (fail node "private Var ~A" (second cell))))

(defun namespace-var-p (cell)
  ;; Native class and constructor bindings share the compiler's table.
  ;; A def or intern cell has a metadata slot even when its value is a class.
  (and cell
       (or (cddr cell)
           (and (not (native-class-p (car cell)))
                (char/= (char (second cell) (1- (length (second cell)))) #\.)))))

(defun namespace-vars (library public-only)
  (let ((prefix (concatenate 'string library "/")) (vars (map-literal)))
    (maphash (lambda (name cell)
               (when (and (eql 0 (search prefix name)) (or (not public-only) (public-var-p cell))
                          (namespace-var-p cell))
                 (setf vars (map-put vars (clojure-name (subseq name (length prefix))) cell))))
             *vars*)
    vars))

(defun public-names (library)
  (collect-items (map-keys (namespace-vars library t))))

(defun ns-interns (x &optional public-only)
  (namespace-vars (symbol-name (namespace-ref-name (require-namespace x))) public-only))

(defun named-var (name)
  (let ((cell (find-var-cell name)))
    (when (namespace-var-p cell) cell)))

(defun find-qualified-var (symbol)
  (unless (and (name-p symbol) (name-namespace symbol))
    (error "find-var requires a qualified symbol"))
  (unless (gethash (name-namespace symbol) *namespaces*)
    (error "unknown namespace ~A" (name-namespace symbol)))
  (named-var (symbol-name symbol)))

(defun ns-resolve (ns env-or-symbol &optional (symbol nil supplied))
  (let* ((*namespace* (symbol-name (namespace-ref-name (require-namespace ns))))
         (item (if supplied symbol env-or-symbol))
         (links (gethash *namespace* *namespaces*)))
    (unless (name-p item) (error "resolve expects a symbol"))
    (when (and supplied (has-entry env-or-symbol item)) (return-from ns-resolve nil))
    (let* ((text (symbol-name item))
           (cell (find-var-cell (resolve-name text))))
      (cond ((namespace-var-p cell) cell)
            ((name-namespace item) nil)
            ((native-class-p (car cell)) (car cell))
            (t
             (let ((core (find-var-cell (concatenate 'string "clojure.core/" text))))
               (cond ((native-class-p (car core)) (car core))
                     ((and (imports-core-p links) (namespace-var-p core)) core)
                     (t (car (protocol-interface-cell text))))))))))

(defun unavailable-host (node)
  (fail node "Java interop is unavailable in native egclj"))

(defun unbound-name (node name)
  ;; Look up native constructors and namespaces first. Only diagnose a
  ;; host reference after ordinary resolution has failed.
  (let ((slash (position #\/ name)))
    (when (or (eql 0 (search "java." name)) (eql 0 (search "javax." name))
              (eql 0 (search "clojure.lang." name))
              (and (plusp (length name))
                   (or (char= (char name 0) #\.) (char= (char name (1- (length name))) #\.)
                       (and slash (upper-case-p (char name 0))))))
      (unavailable-host node)))
  (fail node "unbound name ~A" name))

(defun namespace-path (node name)
  (unless (and (plusp (length name))
               (not (char= (char name 0) #\.))
               (not (char= (char name (1- (length name))) #\.))
               (not (search ".." name))
               (every (lambda (c) (or (alphanumericp c) (find c ".-_"))) name))
    (fail node "invalid namespace ~A" name))
  (let* ((path (concatenate 'string *source-root*
                            (substitute #\/ #\. (substitute #\_ #\- name)) ".clj"))
         (shared (concatenate 'string path "c")))
    (if (and (not (probe-file path)) (probe-file shared)) shared path)))

(defun forget-library (name)
  (remhash name *namespaces*)
  (let ((prefix (concatenate 'string name "/")))
    (dolist (table (list *vars* *macros*))
      (let ((keys nil))
        (maphash (lambda (key value)
                   (declare (ignore value))
                   (when (eql 0 (search prefix key)) (push key keys))) table)
        (dolist (key keys) (remhash key table))))))

(defun require-library (node name)
  (when (member name *loading* :test #'equal) (fail node "circular require of ~A" name))
  (unless (gethash name *namespaces*)
    ;; A library's ns form changes its own binding, even when loading
    ;; fails partway through. The caller keeps its previous namespace.
    (let ((path (namespace-path node name))
          (*dynamic-bindings* (cons (dynamic-binding *ns-var* (var-value *ns-var*))
                                    *dynamic-bindings*))
          (*namespace* name) (*loading* (cons name *loading*)))
      (with-open-file (in path :if-does-not-exist nil)
        (unless in (fail node "cannot load ~A from ~A" name path))
        (let* ((source (make-source :stream in :name path))
               (first (read-form source)) (items (and first (form-value first))))
          (unless (and (equal (operator-name items) "ns") (second items)
                       (eq (form-value (second items)) (clojure-name name)))
            (fail node "~A must start with (ns ~A ...)" path name))
          (handler-case
              (progn
                (top-level first)
                (loop for form = (read-form source) while form do
                  (when (equal (operator-name (form-value form)) "ns")
                    (fail form "unexpected second namespace in ~A" path))
                  (top-level form)))
            (error (condition)
              (forget-library name)
              (error condition))))))))

(defun add-link (node key value links)
  (let ((prior (assoc key links :test #'equal)))
    (cond ((null prior) (acons key value links))
          ((equal (cdr prior) value) links)
          (t (fail node "conflicting import for ~A" key)))))

(defun require-spec (spec links)
  (let* ((parts (if (vector-form-p (form-value spec)) (bindings spec) (list spec)))
         (name (if parts (symbol-name (identifier (first parts))) (fail spec "empty require")))
         (alias nil) (refers nil) (renames nil))
    (loop for (option arg) on (cdr parts) by #'cddr for key = (form-value option) do
      (unless arg (fail option "missing require option value"))
      (cond ((eq key (keyword-name "as")) (setf alias (symbol-name (identifier arg))))
            ((eq key (keyword-name "refer"))
             (setf refers (if (eq (form-value arg) (keyword-name "all")) :all
                              (mapcar #'identifier (bindings arg)))))
            ((eq key (keyword-name "rename"))
             (let ((map (form-value arg)))
               (unless (and (map-form-p map) (not (map-form-set-p map)))
                 (fail arg "expected a rename map"))
               (loop for (from to) on (map-form-items map) by #'cddr do
                 (push (cons (identifier from) (identifier to)) renames))))
            (t (fail option "unsupported require option ~A" key))))
    (require-library spec name)
    (when alias
      (setf (imports-aliases links) (add-link spec alias name (imports-aliases links))))
    (dolist (item (if (eq refers :all) (public-names name) refers))
      (let* ((target (concatenate 'string name "/" (symbol-name item)))
             (local (symbol-name (or (cdr (assoc item renames)) item)))
             (cell (gethash target *vars*)))
        (unless (public-var-p cell)
          (fail spec "no public Var ~A" target))
        (when (and (gethash (qualify local) *vars*) (not (equal (qualify local) target)))
          (fail spec "conflicting definition for ~A" local))
        (setf (imports-refers links) (add-link spec local target (imports-refers links)))))))

(defun install-require-specs (specs)
  (unless specs (error "require expects at least one library"))
  (let ((links (copy-imports (gethash *namespace* *namespaces*))))
    (dolist (spec specs) (require-spec spec links))
    (setf (gethash *namespace* *namespaces*) links))
  nil)

(defun quoted-require-spec-p (node)
  (let ((items (form-value node)))
    (and (equal (operator-name items) "quote") (= 2 (length items)))))

(defun require-values (&rest specs)
  (let ((*namespace* (symbol-name (namespace-ref-name (var-value *ns-var*)))))
    (install-require-specs (mapcar (lambda (x) (source-form x "<require>")) specs))))

(defun enter-namespace (node args)
  (unless args (fail node "expected a namespace name"))
  (let* ((name (symbol-name (identifier (pop args))))
         (previous (gethash name *namespaces*))
         (links (if previous (copy-imports previous) (make-imports name))))
    (when (and args (stringp (form-value (car args)))) (pop args))
    (let ((*namespace* name))
      (dolist (clause args)
        (let ((parts (form-value clause)))
          (when (and (consp parts) (eq (form-value (car parts)) (keyword-name "import")))
            (unavailable-host clause))
          (unless (and (consp parts) (eq (form-value (car parts)) (keyword-name "require")))
            (fail clause "unsupported namespace clause"))
          (dolist (spec (cdr parts)) (require-spec spec links)))))
    (setf (imports-core-p links) t (gethash name *namespaces*) links *namespace* name)
    (set-var-value *ns-var* (imports-identity links)))
  nil)
