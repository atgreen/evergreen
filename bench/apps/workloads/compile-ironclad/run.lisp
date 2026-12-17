;;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;;; Compile and load Ironclad (about 41,000 lines) from source through ASDF,
;;;; into an empty compiled-file cache, then check one digest.
(in-package :bench-app)

(defun run ()
  (asdf:load-system :ironclad)
  (unless (string= (funcall (find-symbol "BYTE-ARRAY-TO-HEX-STRING" "IRONCLAD")
                            (funcall (find-symbol "DIGEST-SEQUENCE" "IRONCLAD") :sha256
                                     (funcall (find-symbol "ASCII-STRING-TO-BYTE-ARRAY" "IRONCLAD") "abc")))
                   "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    (error "Wrong SHA-256 digest.")))
