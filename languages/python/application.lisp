;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.python)

;;; Compile and run modules, the REPL and the command line.

(defvar *line-offset* 0)

(defun compile-statement (node scope)
  "Compile one top-level statement to a native function of no arguments.
It returns the value of an expression statement, otherwise None."
  (let ((*scope* scope) (*qualname* nil) (*parameters* nil) (*core-name* :<module>))
    (compile-body 0 (lambda ()
                      (with-function-frame (:module)
                        (if (eq (car node) :expr)
                            (progn (mark-location node) (expression (third node)))
                            (progn (statement node) (result :nil))))))))

(defun compile-module (text)
  "Parse, resolve and compile every statement before running any."
  (let* ((statements (parse-module text))
         (*scopes* (make-hash-table :test 'eq))
         (scope (analyze-module statements)))
    (mapcar (lambda (node) (cons node (compile-statement node scope))) statements)))

(defun run-compiled (compiled &optional echo)
  (dolist (entry compiled)
    (let ((value (with-python-errors (funcall (cdr entry)))))
      (when (and echo (eq (car (car entry)) :expr) value)
        (write-line (py-repr value))
        (finish-output)))))

(defun read-file-text (file)
  (with-open-file (in file :external-format :utf-8)
    (let ((out (make-string-output-stream)))
      (loop (multiple-value-bind (line missing) (read-line in nil nil)
              (unless line (return))
              (write-string line out)
              (unless missing (write-char #\Newline out))))
      (get-output-stream-string out))))

(defun load-module-file (name file)
  (let* ((globals (make-hash-table :test 'equal))
         (module (make-module name globals)))
    (setf (gethash name *modules*) module)
    (module-set module "__file__" (namestring file))
    (let* ((path (namestring file)) (n (length path))
           (package-p (and (>= n 11) (string= path "__init__.py" :start1 (- n 11))))
           (dot (position #\. name :from-end t)))
      (module-set module "__package__" (cond (package-p name) (dot (subseq name 0 dot)) (t "")))
      (when package-p (module-set module "__path__" (py-list (subseq path 0 (- n 12)))))
      (module-set module "__spec__" nil)
      (module-set module "__loader__" nil)
      (module-set module "__doc__" nil))
    (python-handler-case
        (let ((*globals* globals) (*module-name* name) (*source-name* (namestring file)))
          (run-compiled (compile-module (read-file-text file))))
      ;; A module that fails to load is not left half made.
      (error (c) (remhash name *modules*) (resignal c)))
    module))

(defun main-globals (file)
  (let ((globals (make-hash-table :test 'equal)))
    (setf (gethash "__name__" globals) (cons "__main__" "__name__")
          (gethash "__file__" globals) (cons file "__file__")
          (gethash "__doc__" globals) (cons nil "__doc__"))
    (setf (gethash "__main__" *modules*) (%make-py-module "__main__" globals))
    globals))

;;; Reporting

(defun exception-location (e) (or (py-exception-location e) *source-name*))

(defun report (condition)
  (typecase condition
    (py-raised
     (let ((e (delivered (raised-exception condition))))
       (print-exception-chain e)))
    (python-syntax-error (format *error-output* "~A~%" condition))
    (incomplete-source (format *error-output* "~A: SyntaxError: unexpected end of input~%" *source-name*))
    (t (format *error-output* "~A: ~A~%" (current-location) (lisp-message condition))))
  (finish-output *error-output*))

(defun print-exception-chain (e &optional seen)
  (let ((cause (py-exception-cause e))
        (context (and (not (py-exception-suppress-context e)) (py-exception-context e))))
    (cond ((and cause (not (member cause seen)))
           (print-exception-chain cause (cons e seen))
           (format *error-output* "~%The above exception was the direct cause of the following exception:~%~%"))
          ((and context (not (member context seen)))
           (print-exception-chain context (cons e seen))
           (format *error-output* "~%During handling of the above exception, another exception occurred:~%~%"))))
  (format *error-output* "~A: ~A~%" (exception-location e) (exception-text e)))

(defun system-exit-p (c)
  (and (typep c 'py-raised) (instancep (raised-exception c) (builtin-type "SystemExit"))))

(defun exit-with (c)
  (finish-output)
  (let* ((args (py-exception-args (raised-exception c)))
         (code (if (plusp (length args)) (svref args 0) nil)))
    (cond ((null code) (egcl-ext:exit :code 0))
          ((integerp code) (egcl-ext:exit :code code))
          (t (format *error-output* "~A~%" (py-str code)) (finish-output *error-output*)
             (egcl-ext:exit :code 1)))))

(defmacro reporting-errors ((&key (on-error '(egcl-ext:exit :code 1))) &body body)
  `(python-handler-case
       ;; No handler took a Lisp error that gets here.
       (handler-bind ((error (lambda (c)
                               (unless (typep c 'py-raised)
                                 (show-lisp-backtrace c)
                                 (finish-running)))))
         ,@body)
     (error (c)
       (when (system-exit-p c) (exit-with c))
       (finish-output)
       (report c)
       ,on-error)))

;;; Running

(defun run-file (file)
  (let ((*source-name* file) (*globals* (main-globals file)))
    (setf *search-path* (cons (directory-namestring (merge-pathnames file)) *search-path*))
    (reporting-errors ()
      (run-compiled (compile-module (read-file-text file))))
    (finish-output)))

(defun run-module (dotted)
  "Run a module found on the search path as the main program (-m)."
  (let ((dot (position #\. dotted :from-end t)) (file nil))
    (reporting-errors ()
      (with-python-errors
        (when dot (import-module (subseq dotted 0 dot)))
        (setf file (or (find-module-file (format nil "~A.__main__" dotted) t)
                       (find-module-file dotted t)
                       (py-error "ModuleNotFoundError" "No module named '~A'" dotted)))))
    (setf (car *argv*) file)
    (let ((*source-name* file) (*globals* (main-globals file)))
      (reporting-errors ()
        (run-compiled (compile-module (read-file-text file))))
      (finish-output))))

(defun compile-only (files)
  (dolist (file files)
    (let ((*source-name* file) (*globals* (main-globals file)))
      (handler-case (progn (compile-module (read-file-text file)) (format t "ok ~A~%" file))
        (error (c) (format t "FAIL ~A: ~A~%" file (lisp-message c)))))))

(defun search-path-from-environment ()
  ;; The program's directory or "" comes first, then PYTHONPATH.
  (let ((path (egcl-ext:getenv "PYTHONPATH")) (dirs nil) (start 0))
    (when path
      (loop for end = (position #\: path :start start)
            do (let ((dir (subseq path start end)))
                 (when (plusp (length dir))
                   (push (if (char= (char dir (1- (length dir))) #\/) dir (concatenate 'string dir "/")) dirs)))
               (if end (setf start (1+ end)) (return))))
    (cons "" (nreverse dirs))))

(defun run-text (text name)
  (let ((*source-name* name) (*globals* (main-globals name)))
    (reporting-errors ()
      (run-compiled (compile-module text)))
    (finish-output)))

(defun compound-p (statements)
  (some (lambda (s) (member (car s) '(:def :class :if :while :for :try :with))) statements))

(defun repl (interactive noinform)
  (let ((*source-name* "<stdin>") (*globals* (main-globals "<stdin>")) (line-number 0) (pending nil))
    (when (and interactive (not noinform))
      (format t "Evergreen Python ~A~%Type exit() or press Ctrl-D to exit.~%" (lisp-implementation-version))
      (finish-output))
    (flet ((prompt (text)
             (when interactive (format *error-output* "~A" text) (finish-output *error-output*)))
           (next-line ()
             ;; LINE-NUMBER is always the number of the line just returned.
             (if pending
                 (destructuring-bind (line . number) (pop pending)
                   (setf line-number number)
                   line)
                 (let ((line (read-line *standard-input* nil nil)))
                   (when line (incf line-number))
                   line))))
      (loop
        (prompt ">>> ")
        (let ((first (next-line)) (start line-number))
          (unless first (when interactive (terpri)) (return))
          (when (plusp (length (string-trim " 	" first)))
            (let ((buffer first) (statements nil) (done nil))
              (loop until done do
                (handler-case
                    (let ((parsed (parse-module (format nil "~A~%" buffer))))
                      (if (and (compound-p parsed)
                               (plusp (length (string-trim " 	" (subseq buffer (1+ (or (position #\Newline buffer :from-end t) -1)))))))
                          ;; A block ends with a blank line, or a new unindented statement.
                          (progn
                            (prompt "... ")
                            (let ((more (next-line)))
                              (cond ((null more) (setf statements parsed done t))
                                    ((zerop (length (string-trim " 	" more))) (setf statements parsed done t))
                                    ((and (plusp (length more)) (not (find (char more 0) " 	"))
                                          (not (member (first-word more) '("else" "elif" "except" "finally") :test #'string=)))
                                     (push (cons more line-number) pending)
                                     (setf statements parsed done t))
                                    (t (setf buffer (format nil "~A~%~A" buffer more))))))
                          (setf statements parsed done t)))
                  (incomplete-source ()
                    (prompt "... ")
                    (let ((more (next-line)))
                      (if more (setf buffer (format nil "~A~%~A" buffer more))
                          (progn (format *error-output* "<stdin>:~D:1: SyntaxError: unexpected end of input~%" start)
                                 (setf done t)))))
                  (python-syntax-error (c)
                    (let ((*source-name* "<stdin>"))
                      (format *error-output* "<stdin>:~D:~D: SyntaxError: ~A~%"
                              (+ start (syntax-error-line c) -1) (syntax-error-column c) (syntax-error-message c)))
                    (setf done t statements nil))))
              (when statements
                (reporting-errors (:on-error nil)
                  (let* ((*scopes* (make-hash-table :test 'eq))
                         (scope (analyze-module statements))
                         (*line-offset* (1- start)))
                    (run-compiled (mapcar (lambda (node) (cons node (compile-statement (shift-lines node) scope)))
                                          statements)
                                  t)))))))))))

(defun first-word (line)
  (let* ((s (string-left-trim " 	" line))
         (end (or (position-if-not #'identifier-char-p s) (length s))))
    (subseq s 0 end)))

(defun shift-lines (node)
  ;; REPL chunks are parsed from line 1. Report lines of the session.
  (when (plusp *line-offset*)
    (labels ((walk (x)
               (when (consp x)
                 (if (and (integerp (car x)) (integerp (cdr x)))
                     nil
                     (progn
                       (when (and (keywordp (car x)) (consp (cdr x)) (consp (cadr x))
                                  (integerp (car (cadr x))) (integerp (cdr (cadr x))))
                         (setf (cadr x) (cons (+ (car (cadr x)) *line-offset*) (cdr (cadr x)))))
                       (walk (car x)) (walk (cdr x)))))))
      (walk node)))
  node)

(defun start (&optional step)
  (egcl.xc::enter-compiler-step)
  (when (eql step 1) (return-from start 1))
  (let ((*tier* :auto) (egcl.xc::*sample-helper-operands* (eql step 2))
        (args (cdr (egcl-ext:raw-command-line-arguments)))
        (file nil) (command nil) (module nil) (inspect nil) (noinform nil))
    (loop while args for arg = (pop args) do
      (cond ((equal arg "--noinform") (setf noinform t))
            ((equal arg "--tier") (setf *tier* (parse-tier (pop args))))
            ((equal arg "-i") (setf inspect t))
            ((equal arg "-q") (setf noinform t))
            ((equal arg "-c") (setf command (pop args)) (return))
            ((equal arg "-m") (setf module (pop args)) (return))
            ;; Diagnostic: parse and compile each named file without running it.
            ((equal arg "--compile-only") (compile-only args) (egcl-ext:exit :code 0))
            ((equal arg "--") (setf file (pop args)) (return))
            ((equal arg "-") (setf file "-") (return))
            ((and (> (length arg) 1) (char= (char arg 0) #\-))
             (format *error-output* "egpy: unknown option ~A~%" arg)
             (egcl-ext:exit :code 2))
            (t (setf file arg) (return))))
    (setf *argv* (cons (cond (command "-c") (module "-m") (file file) (t "")) args)
          *search-path* (search-path-from-environment)
          ;; Compiled code holds this very cons. Update it, never replace it.
          (car *location*) "<unknown>")
    (define-native-modules)
    (finish-native-modules)
    (cond (command (run-text command "<string>"))
          (module (run-module module))
          ((and file (not (equal file "-")))
           (unless (probe-file file)
             (format *error-output* "egpy: can't open file '~A': No such file or directory~%" file)
             (egcl-ext:exit :code 2))
           (run-file file))
          ((or inspect (interactive-stream-p *standard-input*))
           (repl (interactive-stream-p *standard-input*) noinform))
          (t (run-text (with-output-to-string (out)
                         (loop for line = (read-line *standard-input* nil nil) while line
                               do (write-line line out)))
                       "<stdin>")))
    (finish-output)
    (egcl-ext:exit :code 0)))

(defun compile-t2 (function done)
  "FUNCTION compiled with T2 from the Core EGCL kept when it was loaded,
or FUNCTION itself when it kept none. Its closures are compiled first:
their code is in its link table. DONE maps old code to new."
  (or (gethash function done)
      (setf (gethash function done)
            (multiple-value-bind (core pools) (egcl.xc::loaded-core function)
              (if (null core) function
                  (let ((links (map 'vector (lambda (x) (if (functionp x) (compile-t2 x done) x))
                                    (aref pools 0))))
                    (egcl-prim:install-code
                     (coerce (egcl.xc::emit-assigned-x64
                              (egcl.xc::build-assigned-machine core 1 1 :target :x64))
                             'simple-vector)
                     (vector links (aref pools 1) (aref pools 2) (aref pools 3)))))))))

(defun compile-runtime-t2 ()
  "Replace each function of this package, and the closures it makes,
with T2 code. Run before INITIALIZE-PYTHON, which captures function
objects and makes the builtin methods."
  (when (eq egcl.abi::*machine-target* :x64)
    (let ((done (make-hash-table :test 'eq)))
      (do-symbols (s :evergreen.python)
        (when (and (eq (symbol-package s) (find-package :evergreen.python))
                   (fboundp s) (not (macro-function s)) (not (special-operator-p s)))
          (setf (fdefinition s) (compile-t2 (fdefinition s) done)))))))
