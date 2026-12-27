;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Select both targets from the same graph. Preflight every complete native
;; object through the native loader without allocating executable slots.
(let ((n (length (aref (symbol-value 'egcl.xc::*linked-core*) 1)))
      (x64 0) (arm64 0) (bytes 0))
  (loop for id from 1 to n do
    (multiple-value-bind (cfg regions analysis)
        (egcl.xc::build-analyzed-ssa (egcl.xc::linked-core id 1) id 1)
      (let* ((x (egcl.xc::select-machine-function cfg regions analysis :x64))
             (a (egcl.xc::select-machine-function cfg regions analysis :aarch64))
             (object (coerce #+arm64 (egcl.xc::emit-selected-stack-aarch64 a)
                             #-arm64 (egcl.xc::emit-selected-stack x)
                             'simple-vector)))
        (assert (egcl-prim:install-code object nil))
        (incf x64 (hash-table-count (egcl.xc::machine-function-sites x)))
        (incf arm64 (hash-table-count (egcl.xc::machine-function-sites a)))
        (incf bytes (length object)))))
  (list n x64 arm64 bytes))
