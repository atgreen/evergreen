;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(namestring (merge-pathnames "c.lisp" "/a/b/"))
(namestring (merge-pathnames "x/c.lisp" "/a/b/d.txt"))
(namestring (merge-pathnames "/abs/c" "/a/b/d.txt"))
(namestring (merge-pathnames "c" "/a/b/d.txt"))
(namestring (merge-pathnames "" "/a/b/d.txt"))
(namestring (merge-pathnames ".lisp" "/a/"))
(namestring (merge-pathnames (make-pathname :type "fasl") "/a/b/c.lisp"))
(pathname-directory (merge-pathnames "q/" "/a/"))
(pathname-version (merge-pathnames "c" "/a/"))
(enough-namestring "/a/b/c.lisp" "/a/")
(enough-namestring "/x/c.lisp" "/a/")
(enough-namestring "rel/c.lisp" "/a/")
(host-namestring "/a/b")
