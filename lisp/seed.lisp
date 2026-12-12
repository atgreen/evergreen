;;; Shared by the host driver and the first target macro library.
(in-package #:cl-user)

(defmacro when (test &body body)
  (list 'if test (cons 'progn body) nil))

(defmacro unless (test &body body)
  (list 'if test nil (cons 'progn body)))
