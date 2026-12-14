(asdf:defsystem "egcl-asdf-probe"
  :perform (test-op (op system) (declare (ignore op system)) :inline-test)
  :components ((:file "package")
               (:file "consumer" :depends-on ("package"))))
