;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Use the pinned EGCL ports on the source registry as described in README.md.
(asdf:load-system :babel)
(defparameter *bytes* (babel:string-to-octets "Héλ🌲" :encoding :utf-8))
(babel:octets-to-string *bytes* :encoding :utf-8)
(assert (equal (coerce *bytes* 'list) '(72 195 169 206 187 240 159 140 178)))
(assert (string= (babel:octets-to-string *bytes* :encoding :utf-8) "Héλ🌲"))
