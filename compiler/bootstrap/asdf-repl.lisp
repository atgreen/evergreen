(in-package :cl-user)

(defun start-asdf-repl ()
  (setf *package* (find-package :cl-user)
        *default-pathname-defaults* (uiop:getcwd))
  ;; Default registry tree traversal is not available in this image.
  (unless (uiop:getenvp "CL_SOURCE_REGISTRY")
    (asdf:initialize-source-registry '(:source-registry :ignore-inherited-configuration)))
  (egcl-ext::%resident-repl))

(defun main ()
  (assert (string= (asdf:asdf-version) "3.3.7"))
  (egcl-ext:save-lisp-and-die "egcl-asdf" :application t :executable t
                             :toplevel #'start-asdf-repl))
