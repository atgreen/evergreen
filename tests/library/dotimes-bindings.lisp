;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(let ((seen nil)) (multiple-value-list (dotimes (i 6 (values i (reverse seen))) (when (oddp i) (go skip)) (push i seen) skip)))
(let ((i 5) (seen nil)) (declare (special i)) (flet ((current () i)) (list (multiple-value-list (dotimes (i (current) (values (current) (reverse seen))) (declare (special i)) (push (current) seen))) (current))))
(let ((x :outer)) (declare (special x)) (let ((x :inner)) (list (dotimes (i 0 x) (declare (special x))) x)))
(let ((n 20)) (declare (special n)) (flet ((read-n () n)) (list (dotimes (n 9) (declare (special n)) (when (= n 3) (return (read-n)))) n)))
