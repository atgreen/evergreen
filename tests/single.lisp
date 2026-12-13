(in-package #:egcl.xc)

(defun single-core ()
  (make-core-function :arity 3 :homes 5
    :operations '((1 :single-mul 3 0 1)
                  (2 :single-add 4 3 2)
                  (3 :return 4 3 0))))

(defun single-exit-core ()
  ;; A rational fourth argument resumes T1 between the two FP operations.
  (make-core-function :arity 4 :homes 6
    :operations '((1 :single-mul 4 0 1)
                  (2 :add 3 3 3)
                  (3 :single-add 5 4 2)
                  (4 :return 5 4 0))))
