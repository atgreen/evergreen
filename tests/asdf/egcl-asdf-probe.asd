(asdf:defsystem "egcl-asdf-probe"
  :components ((:file "package")
               (:file "consumer" :depends-on ("package"))))
