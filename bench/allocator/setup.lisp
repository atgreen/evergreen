;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; The generated ABI and compiler tree are the first two script arguments.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment" "bootstrap/places"
                "bootstrap/cltl2" "front" "optimize" "regalloc" "facts" "cfg"
                "pruned" "loops" "ranges" "select" "live" "assign"))
  (load (format nil "~A/compiler/~A.lisp" (third sb-ext:*posix-argv*) file)))
(load "tests/single.lisp")
(load "tests/pressure.lisp")
(in-package #:egcl.xc)

(defun integer-chain (length)
  (make-core-function :arity 4 :homes 4
    :operations (nconc (accumulator-updates length 4) (list (list (1+ length) :return 0 1 2 3)))))
