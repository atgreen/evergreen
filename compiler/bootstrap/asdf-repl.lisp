(in-package :cl-user)

(defun start-asdf-repl ()
  (setf *package* (find-package :cl-user)
        *default-pathname-defaults* (uiop:getcwd))
  (egcl-ext::%resident-repl))

(defun main ()
  (assert (string= (asdf:asdf-version) "3.3.7"))
  (egcl-ext:save-lisp-and-die "egcl-asdf" :application t :executable t
                             :toplevel #'start-asdf-repl))
