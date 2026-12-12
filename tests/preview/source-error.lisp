(defpackage :preview-location (:use :cl))
(in-package :preview-location)
(eval-when (:load-toplevel :execute)
  ;; A skipped conditional and multibyte text must not shift the line. λ🦀
  #+sbcl (defun skipped (x x) x)
  (progn
    (defun duplicate (x x) x)))
