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

(defun %software-type () "Linux")
(defun %software-version () (%first-line "/proc/sys/kernel/osrelease"))
(defun %machine-instance () (%first-line "/proc/sys/kernel/hostname"))
(defun %machine-version () nil)
(defun %machine-type ()
  (cond ((member :x86-64 *features*) "X86-64")
        ((member :arm64 *features*) "ARM64")
        ((member :s390x *features*) "S390X")
        ((member :ppc64le *features*) "PPC64LE")
        (t nil)))
(defun %long-site-name () nil)
(defun %short-site-name () nil)

;;; Native functions keep no source, so the lambda expression is unknown.
(defun %function-lambda-expression (function)
  (%require (functionp function))
  (values nil t nil))

(defun %file-author (pathspec)
  (probe-file pathspec)
  nil)

;;; Complex parts are rationals, single floats or double floats.
(defun %upgraded-complex-part-type (typespec &optional environment)
  (declare (ignore environment))
  (let ((head (if (consp typespec) (car typespec) typespec)))
    (cond ((%member-test head '(single-float short-float) (lambda (a b) (eq a b))) 'single-float)
          ((%member-test head '(double-float long-float) (lambda (a b) (eq a b))) 'double-float)
          ((%member-test head '(integer fixnum bit ratio rational mod signed-byte unsigned-byte)
                         (lambda (a b) (eq a b)))
           'rational)
          (t 'real))))

;;; Modules are files. Without PATHNAMES, ask ASDF when it is loaded.
(declaim (special *modules*))
(defun %require-module (module &optional pathnames)
  (let ((name (string module)))
    (unless (%member-test name *modules* (lambda (a b) (string= a b)))
      (cond (pathnames
             (dolist (path (if (listp pathnames) pathnames (list pathnames)))
               ;; LOAD is %LOAD-SOURCE here, present only with the resident compiler.
               (funcall (fdefinition (quote %load-source)) path)))
            ((find-package "ASDF")
             (funcall (intern "REQUIRE-SYSTEM" "ASDF") name))
            (t (error "Don't know how to REQUIRE ~A" name))))
    nil))
