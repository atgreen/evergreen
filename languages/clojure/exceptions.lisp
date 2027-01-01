;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.clojure)

(define-condition invalid-argument (simple-error) ())
(define-condition invalid-reference-state (simple-error) ())

(defun no-matching-clause (value)
  (error 'invalid-argument :format-control "No matching clause: ~A"
                           :format-arguments (list (str value))))

(define-condition assertion-failure (error)
  ((location :initarg :location :reader assertion-location)
   (message :initarg :message :reader assertion-message))
  (:report (lambda (condition out)
             (format out "~A: ~A" (assertion-location condition) (assertion-message condition)))))

(defun assertion-failed (location message)
  (error 'assertion-failure :location location :message message))

(defun check-assertion (value location)
  (when (member value '(nil :false))
    (assertion-failed location "Assert failed")))

(define-condition native-exception (error)
  ((message :initarg :message :reader info-message)
   (proxy :initform nil :initarg :proxy :reader exception-proxy)
   (cause :initarg :cause :reader info-cause))
  (:report (lambda (condition out)
             (write-string (or (info-message condition) (exception-text condition)) out))))

(define-condition checked-exception (native-exception) ())
(define-condition runtime-exception (native-exception) ())
(define-condition unsupported-operation (runtime-exception) ())
(define-condition exception-info (runtime-exception)
  ((data :initarg :data :reader info-data)))

(defun exception-text (x)
  (typecase x
    (exception-info (concatenate 'string "clojure.lang.ExceptionInfo: "
                                 (or (info-message x) "null") " " (str (info-data x))))
    (native-exception
     (let ((type (if (typep x 'checked-exception) "java.lang.Exception" "java.lang.RuntimeException")))
       (if (info-message x) (concatenate 'string type ": " (info-message x)) type)))
    (t (princ-to-string x))))

(defun check-exception-arguments (message cause)
  (unless (or (null message) (stringp message)) (error "expected a string or nil message"))
  (unless (or (null cause) (typep cause 'error)) (error "expected an exception or nil cause")))

(defun exception-constructor (type &optional proxy)
  (lambda (&optional message (cause nil supplied))
    (when (and (not supplied) (typep message 'error))
      (setf cause message message (exception-text cause)))
    (check-exception-arguments message cause)
    (make-condition type :message message :cause cause :proxy proxy)))

(defun exception-info (message data &optional cause)
  (check-exception-arguments message cause)
  (unless (or (null data) (and (pmap-p data) (not (pmap-set-p data))))
    (error "ex-info expects a map or nil"))
  (make-condition 'exception-info :message message :data (or data (map-literal)) :cause cause))

(defun exception-procedures (bind)
  (dolist (name '("Exception." "java.lang.Exception."))
    (funcall bind name (exception-constructor 'checked-exception)))
  (dolist (name '("RuntimeException." "java.lang.RuntimeException."))
    (funcall bind name (exception-constructor 'runtime-exception)))
  (funcall bind "ex-info" #'exception-info)
  (funcall bind "ex-data" (lambda (x) (when (typep x 'exception-info) (info-data x))))
  (funcall bind "ex-cause" (lambda (x) (when (typep x 'native-exception) (info-cause x))))
  (funcall bind "ex-message" (lambda (x)
                               (typecase x
                                 (assertion-failure (assertion-message x))
                                 (native-exception (info-message x))
                                 (error (princ-to-string x))))))

(defun exception-category (node)
  ;; These names select native condition categories. No class loader
  ;; or Java exception objects are involved.
  (let ((name (symbol-name (identifier node))))
    (cond ((member name '("Throwable" "java.lang.Throwable") :test #'equal)
           'error)
          ((member name '("RuntimeException" "java.lang.RuntimeException") :test #'equal)
           '(and error (not assertion-failure) (not checked-exception)))
          ((member name '("Exception" "java.lang.Exception") :test #'equal)
           '(and error (not assertion-failure)))
          ((member name '("AssertionError" "java.lang.AssertionError") :test #'equal)
           'assertion-failure)
          ((equal name "clojure.lang.ExceptionInfo") 'exception-info)
          ((member name '("UnsupportedOperationException" "java.lang.UnsupportedOperationException")
                   :test #'equal)
           'unsupported-operation)
          ((member name '("IllegalStateException" "java.lang.IllegalStateException") :test #'equal)
           'invalid-reference-state)
          ((member name '("IllegalArgumentException" "java.lang.IllegalArgumentException") :test #'equal)
           'invalid-argument)
          ((member name '("ArithmeticException" "java.lang.ArithmeticException") :test #'equal)
           'arithmetic-error)
          (t (fail node "unsupported native catch type ~A" name)))))

(defun try-handler (categories)
  (lambda (body cleanup &rest handlers)
    (unwind-protect
         (handler-case (funcall body)
           (error (condition)
             (loop for type in categories for fn in handlers
                   when (typep condition type) return (funcall fn condition)
                   finally (error condition))))
      (when cleanup (funcall cleanup)))))

(defun compile-try (forms)
  (let ((body nil) (cleanup nil) (types nil) (handlers nil))
    (dolist (entry forms)
      (let* ((items (form-value entry)) (op (operator-name items)))
        (cond
          (cleanup (fail entry "finally must be last"))
          ((equal op "catch")
           (unless (cddr items) (fail entry "catch requires a type and name"))
           (push (exception-category (second items)) types)
           (let ((name (identifier (third items))))
             (push (field-closure 1
                     (lambda ()
                       (push (cons name 0) (builder-locals *body*))
                       (body-forms (cdddr items) nil)))
                   handlers)))
          ((equal op "finally") (setf cleanup (field-closure 0 (lambda () (body-forms (cdr items) nil)))))
          (types (fail entry "only catch or finally may follow catch"))
          (t (push entry body)))))
    ;; These closures establish an unwind boundary. A recur inside try
    ;; must target a loop within the same boundary.
    (let ((thunk (field-closure 0 (lambda () (body-forms (nreverse body) nil)))))
      (apply #'result :invoke (literal (try-handler (nreverse types)))
             thunk (or cleanup (literal nil)) (nreverse handlers)))))

(defun compile-throw (node args)
  (unless (= 1 (length args)) (fail node "throw requires one exception"))
  (result :invoke (literal (lambda (x)
                             (unless (typep x 'error) (error "throw expects an exception"))
                             (error x)))
          (expression (car args))))
