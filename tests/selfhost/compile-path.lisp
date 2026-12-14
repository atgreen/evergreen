;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun output-name (source &rest keys)
    (namestring (apply 'compile-file-pathname source keys)))
  (defun compilation-paths ()
    (let ((*default-pathname-defaults* (pathname "/build/base.foo")))
      (list (output-name "src/hello.lisp")
            (output-name "src/hello.cl" :output-file "other")
            (output-name "/src/hello.lisp" :output-file "cache/")
            (output-name "src/hello.lsp" :output-file "/out/")
            (output-name "hello" :output-file "cache/new.bin" :verbose nil)
            (output-name "λ.lisp" :output-file "other.")
            (output-name (pathname "/lib/abc.lisp") :output-file (pathname "tmp"))
            (pathname-version (compile-file-pathname "hello.lisp"))))))
(defmacro compiled-names () (list 'quote (compilation-paths)))
(defun main () (values (compiled-names) (compilation-paths)))
