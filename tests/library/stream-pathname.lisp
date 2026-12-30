;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A file stream is a pathname designator (CLHS 19.1.2): PATHNAME,
;;; TRUENAME and COMPILE-FILE accept one (GitHub #670, COMPILE-FILE.13/.14).
(let ((path (merge-pathnames "egcl-stream-pathname-test.lisp")))
  (with-open-file (out path :direction :output :if-exists :supersede)
    (write-string "(defun sp-f () :compiled)" out))
  (prog1
      (list (with-open-file (s path) (equal (pathname s) path))
            (with-open-file (s path) (equal (namestring (truename s)) (namestring (truename path))))
            (with-open-file (s path)
              (let ((fasl (compile-file s :verbose nil :print nil)))
                (prog1 (progn (load fasl) (sp-f)) (delete-file fasl))))
            (let ((o (open (merge-pathnames "egcl-stream-pathname-out.fasl") :direction :output
                           :if-exists :supersede :if-does-not-exist :create)))
              (close o)
              (let ((fasl (compile-file path :output-file o :verbose nil :print nil)))
                (prog1 (equal (pathname-name fasl) "egcl-stream-pathname-out")
                  (delete-file fasl))))
            (handler-case (pathname 42) (type-error () :type-error)))
    (delete-file path)))
