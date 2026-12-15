;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let* ((s (egcl.xc::%session (egcl.xc::%world)))
         (pair (cons -1 nil))
         (root (vector -4611686018427387904 4611686018427387903 0 pair pair #\λ nil
                       #0* #65*1 #70*010)))
    (setf (cdr pair) root)
    (egcl.xc::literal-root s root)
    (loop for word across (egcl.xc::encode-literal-graph s) collect word)))
