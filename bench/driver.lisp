;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; From runtime/, pass the generated ABI path and destination directory.
(load (second sb-ext:*posix-argv*))
(load "../compiler/core.lisp")
(load "../compiler/template.lisp")
(load "../compiler/bootstrap/world.lisp")
(load "../compiler/bootstrap/literals.lisp")
(load "../compiler/bootstrap/reader.lisp")
(load "../compiler/bootstrap/expand.lisp")
(load "../compiler/bootstrap/environment.lisp")
(load "../compiler/bootstrap/places.lisp")
(load "../compiler/bootstrap/cltl2.lisp")
(load "../compiler/front.lisp")
(dolist (file '("regalloc" "facts" "cfg" "pruned" "loops" "ranges" "select" "live" "assign"
                "inline" "profiles" "assigned" "rewrites" "assigned-x64"))
  (load (format nil "../compiler/~A.lisp" file)))
(load "../bench/compile.lisp")
(in-package #:egcl.xc)
(destructuring-bind (program abi path &optional workload tier flags) sb-ext:*posix-argv*
  (declare (ignore program abi))
  (let* ((mask (if flags (parse-integer flags) 1))
         (*elide-snapshots* (logbitp 0 mask))
         (*prefer-ties* (logbitp 3 mask)))
    (check-type mask (unsigned-byte 4))
    (if workload (compile-pair (pathname path) workload tier)
        (compile-kernels (pathname path)))))
