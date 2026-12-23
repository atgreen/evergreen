;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((p (make-pathname :directory '(:absolute "UP" "down" "Mixed") :name "A-1" :type "txt" :case :common)))
  (list (namestring p) (pathname-directory p :case :common) (pathname-name p :case :common) (pathname-type p :case :common)))
(namestring (make-pathname :defaults #p"/tmp/Foo.txt" :name "BAR" :case :common))
(loop for d in '((:absolute :up) (:absolute :back) (:relative :wild-inferiors :up)) collect (handler-case (directory (make-pathname :directory d)) (file-error () :invalid)))
(pathname-version (merge-pathnames (make-pathname) #p"/tmp/"))
(let* ((p (make-pathname :name "foo")) (q (read-from-string (write-to-string p :readably t))) (table (make-hash-table :test 'equal)))
  (setf (gethash p table) :found)
  (list (equal p q) (gethash q table)))
(progn (setf (logical-pathname-translations "EGCP") '(("**;*.*.*" "/tmp/**/*.*"))) nil)
(let ((p (logical-pathname "EGCP:NAME.FOO"))) (list (pathname-device p) (pathname-name p :case :common) (equal (pathname-host p) (pathname-host (compile-file-pathname p))) (equal (pathname-host p) (pathname-host (compile-file-pathname "x.lisp" :output-file p)))))
