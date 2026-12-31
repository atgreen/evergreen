;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

(defun library-export (spec globals frame)
  (let* ((x (syntax-value spec))
         (rename (and (consp x) (proper-items spec))))
    (when (and rename (not (and (= 3 (length rename))
                                (eq (syntax-value (first rename)) (identifier "rename")))))
      (fail spec "expected (rename old new)"))
    (let* ((name (variable-name (if rename (second rename) spec)))
           (external (if rename (variable-name (third rename)) name))
           (binding (or (gethash name globals) (gethash name frame))))
      (when (or (null binding) (eq binding :unavailable))
        (fail spec "missing definition for export ~A" name))
      (cons external binding))))

(defun library-name (spec)
  (let ((name (datum spec)))
    (unless (and (consp name) (list-length name)
                 (every (lambda (item) (or (name-p item) (typep item '(integer 0)))) name))
      (fail spec "invalid library name"))
    name))

(defun feature-present (node)
  ;; Feature names are data, independent of local variable bindings and
  ;; of the fresh identifiers a macro puts into its expansion.
  (let ((value (syntax-value node)))
    (when (name-p value)
      (return-from feature-present (member (datum node) (scheme-features))))
    (let* ((items (proper-items node)) (op (and items (datum (car items)))) (args (cdr items)))
      (cond ((eq op (identifier "and")) (every #'feature-present args))
            ((eq op (identifier "or")) (some #'feature-present args))
            ((and (eq op (identifier "not")) (= 1 (length args)))
             (not (feature-present (first args))))
            ((and (eq op (identifier "library")) (= 1 (length args)))
             (let ((name (canonical-library-name (library-name (first args)))))
               ;; An empty export list still denotes a library. Check a
               ;; local source declaration without running its body.
               (or (nth-value 1 (gethash name *libraries*))
                   (assoc name *srfi-sources* :test #'equal)
                   (read-library name))))
            (t (fail node "invalid feature requirement"))))))

(defun selected-forms (clauses)
  (loop for (clause . more) on clauses for items = (proper-items clause)
        do (unless items (fail clause "expected a feature requirement"))
           (cond ((eq (datum (car items)) (identifier "else"))
                  (when more (fail clause "else must be last"))
                  (return (cdr items)))
                 ((feature-present (car items)) (return (cdr items))))))

(defun included-forms (node op)
  ;; Source nodes share their file ancestry. Expansion of a function
  ;; body can happen after its source file has already been closed.
  (let* ((files (cdr (proper-items node))) (paths (syntax-paths node))
         (dir (if paths (directory-namestring (car paths)) "")))
    (unless files (fail node "expected an include file name"))
    (loop for spec in files for file = (syntax-value spec) append
      (progn
        (unless (and (stringp file) (plusp (length file)) (not (find (code-char 0) file)))
          (fail spec "expected an include file name"))
        (let* ((path (probe-file (merge-pathnames file dir)))
               (name (if path (namestring path) (fail spec "missing include file ~A" file))))
          (when (member name paths :test #'equal) (fail spec "circular include of ~A" name))
          (with-open-file (in path)
            (loop with input = (make-source :name name :stream in :paths (cons name paths)
                                            :fold-case (eq op (identifier "include-ci")))
                  for form = (read-form input) while form collect form)))))))

(defun define-library (node)
  (let* ((items (proper-items node))
         (name (if (second items) (library-name (second items)) (fail node "missing library name")))
         (env (empty-environment))
         (exports nil) (imports nil) (body nil))
    (when (or (nth-value 1 (gethash name *libraries*))
              (not (eq name (canonical-library-name name))))
      (fail node "library already defined"))
    (loop with pending = (cddr items) while pending for declaration = (pop pending) do
      (let* ((parts (proper-items declaration))
             (op (and parts (syntax-value (car parts)))) (args (cdr parts)))
        (cond ((eq op (identifier "import")) (setf imports (append imports (mapcar #'datum args))))
              ((eq op (identifier "export")) (setf exports (append exports args)))
              ((eq op (identifier "begin")) (setf body (append body args)))
              ((eq op (identifier "cond-expand"))
               (setf pending (append (selected-forms args) pending)))
              ((eq op (identifier "include-library-declarations"))
               (setf pending (append (included-forms declaration op) pending)))
              ((or (eq op (identifier "include")) (eq op (identifier "include-ci")))
               (setf body (append body (included-forms declaration op))))
              (t (fail declaration "unsupported library declaration")))))
    (import-sets env imports *libraries*)
    (let* ((*globals* (scheme-env-globals env))
           (*imported-bindings* (scheme-env-imports env))
           (*syntax-environment* (scheme-env-syntax env))
           (frame (car *syntax-environment*))
           (expanded (expand-body body *syntax-environment* t))
           (public (loop for spec in exports collect (library-export spec *globals* frame))))
      (unless (= (length public) (length (remove-duplicates public :key #'car)))
        (fail node "duplicate exported name"))
      ;; Install all definitions together so mutually recursive procedures
      ;; see one set of cells. Publish only after successful initialization.
      (execute-form (at node (cons (at node (identifier "begin")) expanded)))
      (retain-library-bindings *globals* frame)
      (setf (gethash name *libraries*) public)))
  +unspecified+)

(defvar *library-roots* nil)

(defun directory-prefix (dir)
  (if (char= #\/ (char dir (1- (length dir)))) dir (concatenate 'string dir "/")))

(defun environment-path (variable)
  ;; Empty components never implicitly add the working directory.
  (loop with path = (or (egcl-ext:getenv variable) "")
        for start = 0 then (1+ end)
        for end = (position #\: path :start start)
        for dir = (subseq path start end)
        when (plusp (length dir)) collect (directory-prefix dir)
        while end))

(defvar *loading-libraries* nil)

(defun library-path (name)
  ;; Library components are single file names under a search root.
  ;; Reject separators and relative directory components.
  (when (every (lambda (part)
                 (or (typep part '(integer 0))
                     (and (name-p part)
                          (let ((text (symbol-name part)))
                            (and (plusp (length text))
                                 (not (member text '("." "..") :test #'equal))
                                 (not (find-if (lambda (ch) (or (zerop (char-code ch))
                                                                (find ch "/\\\\*?[]")))
                                               text))))))) name)
    (format nil "~{~A~^/~}.sld"
            (mapcar (lambda (part) (if (name-p part) (symbol-name part) part)) name))))

(defun parse-library (name input)
  (let ((node (read-form input)))
    (unless (and node (eq (source-operator node) (identifier "define-library"))
                 (second (proper-items node))
                 (equal name (library-name (second (syntax-value node))))
                 (null (read-form input)))
      (error "~A: expected one matching library declaration" (source-name input)))
    node))

(defun read-library (name)
  (let ((file (library-path name))
        (source (cdr (assoc name *srfi-sources* :test #'equal))))
    (when source
      (with-input-from-string (in source)
        (return-from read-library
          (parse-library name (make-source :name file :stream in)))))
    (when file
      (loop for root in *library-roots* for path = (concatenate 'string root file) do
        (with-open-file (in path :if-does-not-exist nil)
          (when in
            (return (parse-library name
                      (make-source :name path :stream in
                                   :paths (list (namestring (truename path))))))))))))

(defun load-library (name)
  (when (member name *loading-libraries* :test #'equal)
    (error "circular library import ~A" name))
  (let ((node (read-library name)) (*loading-libraries* (cons name *loading-libraries*)))
    (when node (define-library node))))

(defun library-exports (name catalog)
  (setf name (canonical-library-name name))
  (unless (nth-value 1 (gethash name catalog)) (load-library name))
  (multiple-value-bind (exports found) (gethash name catalog)
    (unless found (error "unsupported library ~A" name))
    exports))
