;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0


(defun check-osr (name)
  (let* ((definitions (aref (symbol-value 'egcl.xc::*linked-core*) 1))
         (id (1+ (position name definitions :key #'car)))
         (target (egcl.xc::compile-linked-osr id 1)))
    (multiple-value-bind (baseline paired edges)
        (egcl.xc::compile-osr-pair (egcl.xc::linked-core id 1) id 1)
      (list (length edges)
            (equalp target paired)
            (not (null (egcl-prim:install-code target nil)))
            (not (null (egcl-prim:install-code (coerce baseline 'simple-vector) nil)))))))
(check-osr 'loop-worker::accumulate-step)
(check-osr 'loop-worker::signal-loop)
