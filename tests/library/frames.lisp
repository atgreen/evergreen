;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defmacro fr-many-calls (f n) `(+ ,@(loop for i below n collect `(funcall ,f ,i)))) t)
(progn (defun fr-sum (f) (fr-many-calls f 300)) t)
(list (fr-sum '1+) (fr-sum #'identity))
(let ((n 0)) (multiple-value-list (progv (progn (incf n) nil) (progn (incf n) '(42)) (values n :empty))))
(progv '(fr-dynamic) '(17) (list (progv nil nil (symbol-value 'fr-dynamic)) (catch 'fr-exit (progv nil '(unused) (throw 'fr-exit 23))) (symbol-value 'fr-dynamic)))
