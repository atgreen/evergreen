;;; One object per canonical name. All aliases share the same identity.
(declaim (special *registry*))

(defstruct (%package (:constructor %new (canonical aliases uses entries)) (:copier nil))
  canonical aliases uses entries)

(defun %load (descriptors)
  (let ((table (make-hash-table :test 'equal)) (homes (make-hash-table :test 'eq)))
    (loop while descriptors do
      (let* ((row (car descriptors)) (name (car row)) (aliases (car (cdr row)))
             (uses (car (cdr (cdr row)))) (entries (car (cdr (cdr (cdr row)))))
             (symbols (make-hash-table :test 'equal :size (length entries)))
             (pkg (%new name aliases uses symbols)))
        (setf (gethash name table) pkg)
        (loop while aliases do
          (progn (setf (gethash (car aliases) table) pkg)
                 (setf aliases (cdr aliases))))
        (loop while entries do
          (let ((entry (car entries)))
            (setf (gethash (cdr (cdr entry)) homes) pkg)
            (setf (gethash (car entry) symbols) (cdr entry))
            (setf entries (cdr entries))))
        (setf descriptors (cdr descriptors))))
    (cons table homes)))

(defun %symbol-package (symbol)
  (%require (symbolp symbol))
  (let ((pkg (gethash symbol (cdr *registry*)))) pkg))

(defun %packagep (x) (%package-p x))

(defun %find-package (designator)
  (if (%package-p designator) designator
      (let ((pkg (gethash (string designator) (car *registry*)))) pkg)))

(defun %resolve (designator)
  (let ((pkg (find-package designator)))
    (if pkg pkg (error 'package-error :package designator))))

(defun %package-name (designator) (%package-canonical (%resolve designator)))
(defun %package-nicknames (designator) (%package-aliases (%resolve designator)))

(defun %find-symbol (name &optional (designator *package*))
  (%require (stringp name))
  (let* ((pkg (%resolve designator)) (entry (gethash name (%package-entries pkg)))
         (uses (%package-uses pkg)))
    (when entry (return-from %find-symbol (values (cdr entry) (car entry))))
    (loop while uses do
      (let* ((parent (%resolve (car uses))) (item (gethash name (%package-entries parent))))
        (when (eq (car item) :external)
          (return-from %find-symbol (values (cdr item) :inherited)))
        (setf uses (cdr uses))))
    (values nil nil)))

(defun %symbol-name (symbol)
  (%require (symbolp symbol))
  (string symbol))

(defun %keywordp (object)
  (and (symbolp object) (eq (symbol-package object) (find-package "KEYWORD"))))

(defun %copy-name (name)
  (%require (stringp name))
  (let* ((n (length name)) (result (make-string n)))
    (dotimes (i n) (setf (char result i) (char name i)))
    result))

(defun %make-symbol (name)
  (%new-symbol (%copy-name name) nil))

(defun %intern (name &optional (designator *package*))
  (let ((pkg (%resolve designator)))
    (multiple-value-bind (symbol status) (find-symbol name pkg)
      (when status (return-from %intern (values symbol status))))
    (let* ((key (%copy-name name))
           (symbol (%new-symbol key (%package-canonical pkg)))
           (status (if (eq pkg (find-package "KEYWORD")) :external :internal)))
      (setf (gethash symbol (cdr *registry*)) pkg)
      (setf (gethash key (%package-entries pkg)) (cons status symbol))
      (values symbol nil))))

(defun %self-valued-p (symbol)
  (or (eq symbol nil) (eq symbol t) (keywordp symbol)))

(defun %current-value (symbol)
  (%require (symbolp symbol))
  (if (%self-valued-p symbol) symbol (%read-cell symbol '%unbound)))

(defun %boundp (symbol)
  (if (eq (%current-value symbol) '%unbound) nil t))

(defun %symbol-value (symbol)
  (let ((value (%current-value symbol)))
    (if (eq value '%unbound)
        (error 'unbound-variable :name symbol)
        value)))

(defun %set (symbol value)
  (%require (and (symbolp symbol) (not (%self-valued-p symbol))))
  (%write-cell symbol value))

(defun %makunbound (symbol)
  (%require (and (symbolp symbol) (not (%self-valued-p symbol))))
  (%clear-cell symbol))
