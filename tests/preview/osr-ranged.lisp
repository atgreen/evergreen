;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun optional-loop (n &optional (step 2))
  (let ((total 0))
    (dotimes (i n total) (setf total (+ total step)))))

(defun rest-loop (n &optional (step 2) &rest tail)
  (let ((total 0))
    ;; Distinguish an empty list from (NIL) so this probe still imports
    ;; the packet-draining loop as well as the counted loop.
    (dotimes (i n (values total (if tail (car tail) :empty))) (setf total (+ total step)))))
