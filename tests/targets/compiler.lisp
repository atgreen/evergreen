(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals" "bootstrap/reader"
                "bootstrap/expand" "bootstrap/environment" "bootstrap/cltl2"
                "front" "optimize" "regalloc" "facts" "cfg" "pruned" "loops"
                "ranges" "select" "live" "assign" "inline" "profiles" "osr" "assigned-arm64"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)
(load "../profile-path.lisp")
