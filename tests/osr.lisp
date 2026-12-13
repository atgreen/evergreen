;;; Exercise the same header state and Lisp source on both targets.
(in-package #:egcl.xc)

(defun packet-loop-core ()
  (make-core-function :arity 3 :homes 8 :operations
    '((1 :save-values 2) (2 :constant 2 0) (3 :constant 3 0)
      (4 :constant 4 0) (5 :constant 5 1) (6 :bind-special 5 0)
      (7 :label head) (8 :add 3 3 5) (9 :add 4 4 1)
      (10 :branch-eq 3 0 done) (11 :jump head) (12 :label done)
      (13 :poll) (14 :bind-values 6) (15 :read-special 7 0)
      (16 :unbind-special) (17 :return 3 4 6 7))))

(defun nested-loop-core ()
  (let ((session (new-session)))
    (with-input-from-string (in "(defun counted (n m x)
                 (dotimes (i n (values i x))
                   (dotimes (j m) (+ x j))))")
      (lower-seed session (read-target (session-world session) in) nil))))
