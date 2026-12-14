;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Runtime input keeps the additions live. The mask proves both safe.
(defun main (v)
  (let ((x (logand v 63)))
    (+ (+ x x) x)))
