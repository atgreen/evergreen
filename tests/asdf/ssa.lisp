;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Exercise the same optimizer and verifier as the hosted pipeline. Use
;; no source files, preselected slots, or SBCL-side graph construction.
(let ((n (length (aref (symbol-value 'egcl.xc::*linked-core*) 1)))
      (blocks 0) (widest 0) (wide 0))
  (loop for id from 1 to n do
    (let* ((core (egcl.xc::linked-core id 1))
           (cfg (egcl.xc::build-pruned-ssa core id 1))
           (width (egcl.xc::core-function-homes core)))
      (when (> width 62) (incf wide))
      (setf widest (max widest width))
      (incf blocks (length (egcl.xc::cfg-blocks cfg)))))
  (list n blocks wide widest))
