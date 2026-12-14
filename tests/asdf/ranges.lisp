;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Run the general loop and range pipeline against all linked bodies.
(let ((n (length (aref (symbol-value 'egcl.xc::*linked-core*) 1)))
      (loops 0) (safe 0) (constants 0))
  (loop for id from 1 to n do
    (multiple-value-bind (cfg regions analysis)
        (egcl.xc::build-analyzed-ssa (egcl.xc::linked-core id 1) id 1)
      (assert (= id (egcl.xc::cfg-definition cfg)))
      (incf loops (length regions))
      (incf safe (hash-table-count (egcl.xc::range-analysis-safe analysis)))
      (incf constants (hash-table-count (egcl.xc::range-analysis-constants analysis)))))
  (list n loops safe constants))
