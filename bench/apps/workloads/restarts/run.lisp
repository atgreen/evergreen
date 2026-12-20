;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load (merge-pathnames "../../restart-rows.lisp" *load-truename*))
(in-package :bench-app)

(defun run ()
  (unless (= (cl-user::validate-rows 11000) 544500)
    (error "Wrong validation result")))
