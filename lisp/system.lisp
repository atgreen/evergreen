;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Symbol queries and environment information for the package library.

(defun %special-operator-p (symbol)
  (unless (symbolp symbol) (error 'type-error :datum symbol :expected-type 'symbol))
  (and (eq (symbol-package symbol) (find-package "COMMON-LISP"))
       (%member-test (symbol-name symbol)
                '("BLOCK" "CATCH" "EVAL-WHEN" "FLET" "FUNCTION" "GO" "IF" "LABELS" "LET"
                  "LET*" "LOAD-TIME-VALUE" "LOCALLY" "MACROLET" "MULTIPLE-VALUE-CALL"
                  "MULTIPLE-VALUE-PROG1" "PROGN" "PROGV" "QUOTE" "RETURN-FROM" "SETQ"
                  "SYMBOL-MACROLET" "TAGBODY" "THE" "THROW" "UNWIND-PROTECT")
                (lambda (a b) (string= a b)))
       t))

(defun %member-test (item list test)
  (loop while list do
    (when (funcall test item (car list)) (return-from %member-test list))
    (setf list (cdr list)))
  nil)

(defun %compiled-function-p (object) (functionp object))

(declaim (special *gentemp-counter*))
(defun %gentemp (&optional (prefix "T") (package *package*))
  (unless (stringp prefix)
    (error 'type-error :datum prefix :expected-type 'string))
  (unless (and (boundp '*gentemp-counter*) *gentemp-counter*)
    (setf *gentemp-counter* 0))
  (loop while t do
    (setf *gentemp-counter* (+ *gentemp-counter* 1))
    (let ((name (format nil "~A~D" prefix *gentemp-counter*)))
      (unless (nth-value 1 (find-symbol name package))
        (return-from %gentemp (values (intern name package)))))))

(defun %find-all-symbols (name)
  (let ((text (string name)) (found nil))
    (dolist (pkg (list-all-packages))
      (multiple-value-bind (symbol status) (find-symbol text pkg)
        (when (and status (not (%member-test symbol found (lambda (a b) (eq a b)))))
          (setf found (cons symbol found)))))
    found))

(defun %apropos-list (text &optional package)
  (let ((needle (string-upcase (string text))) (found nil))
    (dolist (pkg (if package (list (find-package package)) (list-all-packages)))
      (do-symbols (symbol pkg)
        (when (and (search needle (string-upcase (symbol-name symbol)))
                   (not (%member-test symbol found (lambda (a b) (eq a b)))))
          (setf found (cons symbol found)))))
    found))

(defun %apropos (text &optional package)
  (dolist (symbol (%apropos-list text package))
    (format t "~S~%" symbol))
  (values))

;;; Linux exposes the kernel release and host name as one-line files.
(defun %first-line (path)
  (with-open-file (in path :if-does-not-exist nil)
    (and in (read-line in nil nil))))

(defun %software-type ()
  #+windows "Windows" #+darwin "Darwin" #+wasm64 "WebAssembly" #-(or windows darwin wasm64) "Linux")
(defun %software-version () #-windows (%first-line "/proc/sys/kernel/osrelease"))
(defun %machine-instance ()
  #+windows (%getenv "COMPUTERNAME")
  #-windows (%first-line "/proc/sys/kernel/hostname"))
(defun %machine-version () nil)
(defun %machine-type ()
  (cond ((member :x86-64 *features*) "X86-64")
        ((member :arm64 *features*) "ARM64")
        ((member :s390x *features*) "S390X")
        ((member :ppc64le *features*) "PPC64LE")
        ((member :wasm64 *features*) "WASM64")
        (t nil)))
(defun %long-site-name () nil)
(defun %short-site-name () nil)

;;; Native functions keep no source, so the lambda expression is unknown.
;;; The third value is the name the definition published, if any.
(defun %function-lambda-expression (function)
  (%require (functionp function))
  (values nil t (%function-name function)))

;;; %PUBLISH-FUNCTION names a body "PACKAGE::NAME", "#::NAME" when the
;;; symbol has no package, or with "SETF-" before either for a writer.
;;; Library bodies carry build-time names such as "EGCL-SEQUENCE::%MAPCAR"
;;; or "CAR"; report the exported symbol they define. NIL for anonymous
;;; code and names that no longer resolve.
(defun %function-name (function)
  (let ((text (%native-body function 4)))
    (when (stringp text)
      (or (%parse-function-name text 0)
          (and (> (length text) 5) (string= "SETF-" text :end2 5)
               (let ((symbol (%parse-function-name text 5)))
                 (and symbol (list 'setf symbol))))
          (%library-function-name function text)))))

(defun %name-colons (text start)
  (do ((i start (+ i 1)))
      ((>= (+ i 1) (length text)) nil)
    (when (and (char= (char text i) #\:) (char= (char text (+ i 1)) #\:))
      (return i))))

(defun %parse-function-name (text start)
  (let ((colons (%name-colons text start)))
    (when colons
      (let ((home (subseq text start colons)) (name (subseq text (+ colons 2))))
        (if (string= home "#")
            (make-symbol name)
            (let ((package (find-package home)))
              (and package (values (find-symbol name package)))))))))

(defun %library-function-name (function text)
  (let* ((colons (%name-colons text 0))
         (name (if colons (subseq text (+ colons 2)) text))
         (name (if (and (> (length name) 1) (char= (char name 0) #\%)) (subseq name 1) name)))
    (dolist (home '("COMMON-LISP" "EGCL-EXT" "EGCL-THREAD" "EGCL-MOP" "EGCL-GRAY-STREAMS"))
      (let* ((package (find-package home))
             (symbol (and package (find-symbol name package))))
        ;; Read the function cell directly: FDEFINITION signals for macros.
        (when (and symbol (eq (%diagnostic-body symbol) function))
          (return symbol))))))

(defun %file-author (pathspec)
  (probe-file pathspec)
  nil)

(defun %upgraded-complex-part-type (typespec &optional environment)
  ;; Use the type algebra for classes, intervals, EQL and derived types.
  ;; NIL must remain a subtype of every upgraded part type.
  (dolist (type '(nil rational single-float double-float float) 'real)
    (when (funcall 'subtypep typespec type environment) (return type))))

;;; Modules are files. Without PATHNAMES, ask ASDF when it is loaded.
(declaim (special *modules*))
(defun %require-module (module &optional pathnames)
  (let ((name (string module)))
    (unless (%member-test name *modules* (lambda (a b) (string= a b)))
      (cond (pathnames
             (dolist (path (if (listp pathnames) pathnames (list pathnames)))
               ;; LOAD is %LOAD-SOURCE here, present only with the resident compiler.
               (funcall (fdefinition (quote %load-source)) path)))
            ;; As SBCL's *MODULE-PROVIDER-FUNCTIONS*: ASDF muffles the
            ;; deprecation of REQUIRE-SYSTEM and returns NIL when it has
            ;; no system of that name.
            ((find-package "ASDF")
             (unless (funcall (intern "MODULE-PROVIDE-ASDF" "ASDF") name)
               (error "Don't know how to REQUIRE ~A" name)))
            (t (error "Don't know how to REQUIRE ~A" name))))
    nil))

;;; Function objects for operators the compiler expands inline.
(defun %values-list (list) (values-list list))

(defun %make-string (size &key (initial-element nil supplied) (element-type 'character))
  (if supplied
      (make-string size :initial-element initial-element :element-type element-type)
      (make-string size :element-type element-type)))
