;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :evergreen.scheme)

;; These interfaces are already provided by R7RS. Share bindings so
;; importing a SRFI alongside its standard library never shadows a name.
(defparameter *srfi-reexports*
  '((0 "base" "cond-expand")
    (6 "base" "open-input-string" "open-output-string" "get-output-string")
    (9 "base" "define-record-type")
    (11 "base" "let-values" "let*-values")
    (16 "case-lambda" "case-lambda")
    (23 "base" "error")
    (34 "base" "raise" "guard" "with-exception-handler")
    (39 "base" "make-parameter" "parameterize")
    (98 "process-context" "get-environment-variable" "get-environment-variables")))

(defvar *srfi-sources* nil)

(defun srfi-name (number)
  (list (identifier "srfi") number))

;; Each supported R7RS-large name resolves to its SRFI before lookup,
;; so both imports share one initialization and one set of binding cells.
(defparameter *standard-srfi-libraries*
  (loop for (word number) in '(("list" 1) ("box" 111) ("set" 113)
                               ("hash-table" 125) ("comparator" 128)
                               ("sort" 132) ("vector" 133))
        collect (cons (list (identifier "scheme") (identifier word)) (srfi-name number))))

(defun canonical-library-name (name)
  (or (cdr (assoc name *standard-srfi-libraries* :test #'equal)) name))

(defun bundle-srfis (numbers)
  ;; Save source in the standalone image. Parse and initialize each
  ;; library on demand, with the same loader as an installed .sld.
  (setf *srfi-sources*
        (loop for number in numbers
              for path = (format nil "languages/scheme/srfi/~D.sld" number)
              collect (cons (srfi-name number)
                            (with-open-file (in path)
                              (with-output-to-string (out)
                                (loop for line = (read-line in nil) while line
                                      do (write-line line out))))))))

(defun srfi-features ()
  (loop for number in (append (mapcar #'car *srfi-reexports*) '(112)
                             (mapcar (lambda (entry) (second (car entry))) *srfi-sources*))
        collect (identifier (format nil "srfi-~D" number))))

(defun install-srfis (catalog)
  (loop for (number library . names) in *srfi-reexports*
        for exports = (gethash (list (identifier "scheme") (identifier library)) catalog)
        do (setf (gethash (srfi-name number) catalog)
                 (loop for name in names
                       collect (or (assoc (identifier name) exports)
                                   (error "missing SRFI ~D binding ~A" number name)))))
  (setf (gethash (srfi-name 112) catalog)
        (list (list (identifier "implementation-name") (lambda () "Evergreen Scheme"))
              (list (identifier "implementation-version") #'lisp-implementation-version)
              (list (identifier "cpu-architecture") (lambda () (string-downcase (machine-type))))
              (list (identifier "machine-name") (lambda () (or (machine-instance) +false+)))
              (list (identifier "os-name") #'software-type)
              (list (identifier "os-version") (lambda () (or (software-version) +false+)))))
  catalog)
