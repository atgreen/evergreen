;;; Compiler diagnostics (compiler/bootstrap/diagnostics.lisp): run by
;;; `make test-diagnostics`, which expects DIAGNOSTICS-PASS.
(defpackage :diagnostics-test (:use :cl))
(in-package :diagnostics-test)

(defvar *failures* 0)
(defun check (name actual expected)
  (unless (equal actual expected)
    (incf *failures*)
    (format t "FAIL ~A:~%  got      ~S~%  expected ~S~%" name actual expected)))

(defvar *here* (directory-namestring *load-truename*))

(defun diagnostics (thunk)
  ;; (CLASS NAME LINE COLUMN) for each diagnostic THUNK signals, muffled,
  ;; and THUNK's values.
  (let ((found nil))
    (let ((values (handler-bind ((warning
                                   (lambda (w)
                                     (when (typep w '(or egcl-ext:compiler-warning egcl-ext:compiler-style-warning))
                                       (let ((context (egcl-ext:compiler-diagnostic-context w)))
                                         (push (list (type-of w)
                                                     (string (egcl-ext:compiler-diagnostic-name w))
                                                     (getf context :line) (getf context :column))
                                               found)))
                                     (muffle-warning w))))
                    (multiple-value-list (funcall thunk)))))
      (values (reverse found) values))))

(defun compile-sample (file)
  (let ((source (concatenate 'string *here* file)))
    (uiop:with-temporary-file (:pathname output :type "fasl" :prefix "egcl-diag-"
                               :directory (uiop:default-temporary-directory))
      (multiple-value-bind (found values)
          (diagnostics (lambda () (compile-file source :output-file output)))
        (values found (rest values))))))

(multiple-value-bind (found values) (compile-sample "bad.lisp")
  (check "bad.lisp diagnostics" found
         '((egcl-ext:unused-variable-warning "B" 7 19)
           (egcl-ext:argument-count-warning "CONS" 8 20)
           (egcl-ext:argument-count-warning "GETHASH" 9 19)
           (egcl-ext:argument-count-warning "USES-FREE" 10 27)
           (egcl-ext:ignored-variable-warning "X" 11 25)
           (egcl-ext:unused-variable-warning "U" 12 28)
           (egcl-ext:unused-variable-warning "W" 13 31)
           (egcl-ext:unused-variable-warning "R" 14 43)
           (egcl-ext:undefined-variable-warning "FREE-Y" 5 22)
           (egcl-ext:undefined-function-warning "NO-SUCH-FUNCTION" 6 26)
           (egcl-ext:undefined-function-warning "LISST" 15 22)))
  (check "bad.lisp warnings-p and failure-p" values '(t t)))

(multiple-value-bind (found values) (compile-sample "clean.lisp")
  (check "clean.lisp has no diagnostics" found nil)
  (check "clean.lisp warnings-p and failure-p" values '(nil nil)))

;; COMPILE of a lambda: the same checks.
(check "compile"
       (mapcar (lambda (d) (subseq d 0 2))
               (diagnostics (lambda () (compile nil '(lambda (a) (cons 1 2 3))))))
       '((egcl-ext:argument-count-warning "CONS")
         (egcl-ext:unused-variable-warning "A")))

;; A unit inside a handler reports its deferred warnings inside it.
(check "nested units report to the handler"
       (let ((seen nil))
         (handler-bind ((egcl-ext:undefined-function-warning
                          (lambda (w) (push (string (egcl-ext:compiler-diagnostic-name w)) seen)
                            (muffle-warning w))))
           (with-compilation-unit ()
             (compile nil '(lambda () (diag-missing-1)))
             (push :between seen)
             (compile nil '(lambda () (diag-missing-2)))))
         (reverse seen))
       '(:between "DIAG-MISSING-1" "DIAG-MISSING-2"))

;; The plain-text report, as a handler or log sees it.
(check "report text"
       (handler-case (compile nil '(lambda () (cons 1 2 3)))
         (warning (w) (princ-to-string w)))
       "CONS is called with 3 arguments, but it takes exactly 2 arguments.")
(check "the misspelling hint"
       (let ((notes nil))
         (handler-bind ((egcl-ext:undefined-function-warning
                          (lambda (w) (setf notes (getf (egcl-ext:compiler-diagnostic-context w) :notes))
                            (muffle-warning w))))
           (compile nil '(lambda () (lisst 1))))
         notes)
       '("A function with a similar name exists: LIST."))

(format t "~:[DIAGNOSTICS-FAIL ~D~;DIAGNOSTICS-PASS~]~%" (zerop *failures*) *failures*)
