(in-package #:egcl.xc)

(defun public-package-name (w package)
  (let ((name (gethash package (world-names w))))
    (when (and name (eq package (gethash name (world-packages w)))) name)))

(defun target-find-package (w designator)
  (if (packagep designator)
      (and (public-package-name w designator) designator)
      (values (gethash (string designator) (world-packages w)))))

(defun required-target-package (w name)
  (or (target-find-package w name) (error "Unknown target package ~S" name)))

(defun target-find-symbol (w name package)
  (let ((pkg (required-target-package w package)))
    ;; SBCL's keyword package contains unrelated host and compiler names.
    (if (and (eq pkg (find-package :keyword)) (not (gethash name (world-keywords w))))
        (values nil nil)
        (find-symbol name pkg))))

(defun target-nicknames (w pkg)
  (let ((name (public-package-name w pkg)))
    (sort (loop for key being the hash-keys of (world-packages w) using (hash-value p)
                when (and (eq p pkg) (not (equal key name))) collect key)
          #'string<)))

(defun install-package-helpers (s)
  (let ((w (session-world s)))
    (flet ((helper (name fn) (setf (gethash (standard-name s name) (session-helpers s)) fn)))
      (helper "STRING" #'string)
      (helper "FIND-PACKAGE" (lambda (name) (target-find-package w name)))
      (helper "PACKAGEP" (lambda (x) (and (packagep x) (public-package-name w x) t)))
      (helper "PACKAGE-NAME" (lambda (x) (public-package-name w (required-target-package w x))))
      (helper "PACKAGE-NICKNAMES" (lambda (x) (target-nicknames w (required-target-package w x))))
      (helper "FIND-SYMBOL" (lambda (name &optional (pkg (world-current w)))
                              (target-find-symbol w name pkg)))
      (helper "SYMBOL-PACKAGE" (lambda (symbol)
                                 (let ((name (symbol-home w symbol)))
                                   (and name (target-find-package w name))))))))

(defun package-descriptors (w)
  ;; Serialize target names only. Sort every unordered source, including
  ;; intern tables, so host hash iteration cannot affect literal indices.
  (let ((table (world-packages w)))
    (loop for name in (sort (loop for key being the hash-keys of table collect key) #'string<)
          for pkg = (gethash name table)
          when (equal name (public-package-name w pkg)) collect
            (let ((uses (loop for p in (package-use-list pkg) collect (public-package-name w p)))
                  (entries nil))
              (if (eq pkg (find-package :keyword))
                  (maphash (lambda (key symbol) (push (list* key :external symbol) entries))
                           (world-keywords w))
                  (do-symbols (symbol pkg)
                    (let* ((key (symbol-name symbol)) (status (nth-value 1 (find-symbol key pkg))))
                      (unless (eq status :inherited) (push (list* key status symbol) entries)))))
              (list name (target-nicknames w pkg) (sort uses #'string<)
                    (sort entries #'string< :key #'car))))))

(defun package-entry (s entry descriptors current)
  (let* ((pkg (world-package-library (session-world s)))
         (run (intern "%RUN" pkg)) (registry (intern "*REGISTRY*" pkg)) (args (gensym)))
    (install-definition s
      `(,(standard-name s "DEFUN") ,run (&rest ,args)
         (let ((,registry (,(intern "%LOAD" pkg) ',descriptors)))
           (declare (special ,registry))
           (let ((,(standard-name s "*PACKAGE*") (,(standard-name s "FIND-PACKAGE") ,current)))
             (,(standard-name s "APPLY") (function ,entry) ,args)))) nil t)
    run))
