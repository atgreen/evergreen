;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(asdf:defsystem "egcl-wire"
  :description "One-call binary exchanges between EGCL and foreign bridges"
  :license "GPL-3.0-or-later WITH Classpath-exception-2.0"
  :components ((:file "wire")))
