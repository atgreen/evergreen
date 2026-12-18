;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Recovery must resume at the comparison without repeating INCF.
(defun main (x)
  (let ((i 0))
    (values (if (< (incf i) x) 11 12) i)))
