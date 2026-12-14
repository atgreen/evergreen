;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (step tag escape replace)
  (let ((sum 0) (runs 0))
    (multiple-value-bind (a b)
        (catch tag
          (unwind-protect
               (progn
                 (dotimes (i 6) (setf sum (+ sum step)))
                 (if escape (throw tag (values sum tag)) (values tag sum)))
            (setf runs (+ runs 1))
            (if replace (throw tag (values 71 tag)) nil)))
      (values a b sum runs))))
