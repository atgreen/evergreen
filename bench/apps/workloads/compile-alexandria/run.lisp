;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Compile and load Alexandria from source through ASDF, into an empty
;;;; compiled-file cache. This times each Lisp's own compiler.
(in-package :bench-app)

(defun run ()
  (asdf:load-system :alexandria)
  (unless (equal (funcall (find-symbol "FLATTEN" "ALEXANDRIA") '(1 (2 (3 4)) 5))
                 '(1 2 3 4 5))
    (error "Alexandria did not load.")))
