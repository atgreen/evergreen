;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (step)
  (let ((total 0))
    (dotimes (i 10 total)
      (setf total (+ total step)))))
