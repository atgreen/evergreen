;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A body whose values outnumber the native frame's 1024 homes once each
;;; copy keeps its own, as serapeum's COLLAPSE-DUPLICATES does through
;;; dispatch macros: 40 exclusive branches, each a loop carrying 30.
(defmacro wf-branches (count width) `(case k ,@(loop for b below count collect (let ((vs (loop for i below width collect (intern (format nil "V~D-~D" b i))))) `(,b (do (,@(loop for v in vs for i from 0 collect `(,v ,i (+ ,v k))) (n 0 (1+ n))) ((= n 3) (+ ,@vs)))))) (t :none)))
(defun wf-wide (k) (wf-branches 40 30))
(list (wf-wide 0) (wf-wide 17) (wf-wide 39) (wf-wide 40))
(funcall (compile nil '(lambda (k) (wf-branches 40 30))) 5)
