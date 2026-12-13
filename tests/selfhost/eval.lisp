(in-package :cl-user)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *n* 1)
  (defun value-at-expansion (x) (+ *n* x))
  (defmacro static-value (x) (list 'value-at-expansion x)))
(defmacro probe ()
  (let ((*n* 40) (*read-eval* nil))
    (flet ((value-at-expansion (x) (+ x 100)))
      (list 'quote
            (multiple-value-list
             (eval '(values (static-value 2) (value-at-expansion 3) *n*)))))))
(defun main () (probe))
