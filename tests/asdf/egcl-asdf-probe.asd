;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(asdf:defsystem "egcl-asdf-probe"
  :perform (test-op (op system) (declare (ignore op system)) :inline-test)
  :components ((:file "package")
               (:file "consumer" :depends-on ("package"))))
