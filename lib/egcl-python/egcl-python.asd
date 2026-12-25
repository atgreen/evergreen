;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(asdf:defsystem "egcl-python"
  :description "Embedded CPython calls for EGCL through EGCL-FFI"
  :license "GPL-3.0-or-later WITH Classpath-exception-2.0"
  :depends-on ("egcl-wire")
  :components ((:static-file "bridge.py") (:file "python")))
