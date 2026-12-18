;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; EQUAL and EQUALP compare pathnames by component, and EQUAL hash tables
;;; find a pathname by an equal one (CLHS EQUAL; ANSI COMPILE-FILE.16,
;;; LOAD.17, GitHub #670).
(let ((a (pathname "/tmp/x.lisp")) (b (merge-pathnames "x.lisp" #p"/tmp/")))
  ;; EQ is left out: SBCL interns equal pathnames.
  (list (equal a b) (equalp a b) (equal (list a 1) (list b 1))
        (equal #p"/a/b.c" #p"/a/b.d") (equal #p"/a/b.c" "/a/b.c")
        (let ((h (make-hash-table :test 'equal))) (setf (gethash a h) :found) (gethash b h))
        (let ((h (make-hash-table :test 'equalp))) (setf (gethash a h) :found) (gethash b h))))
