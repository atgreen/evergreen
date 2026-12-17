;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package :bench-app)

(defun run ()
  (asdf:load-system :cl-ppcre)
  (multiple-value-bind (start end)
      (funcall (find-symbol "SCAN" "CL-PPCRE") "[0-9]+" "id=1234;")
    (unless (and (eql start 3) (eql end 7))
      (error "Wrong match offsets."))))
