;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(list #C(1 2) #c (1/2 -3) #C(3 0) #C(4611686018427387904 5))
(list (realpart #c(1 2.0)) (imagpart #c(3d0 4)) (complexp #c(1.0 0)))
(list #+egcl-absent #c(not real numbers) 42)
(multiple-value-list (read-from-string "#c(1 2) end"))
(multiple-value-list (read-from-string "#c(1 2) end" t nil :preserve-whitespace t))
(let ((*read-suppress* t)) (multiple-value-list (read-from-string "#C(ignore)next")))
(mapcar (lambda (s) (handler-case (read-from-string s) (error () :bad))) '("#c()" "#c(1)" "#c(1 2 3)" "#c(x 2)" "#c(1 . 2)" "#c(1 #c(2 3))"))
(let ((*readtable* (copy-readtable)) (old (get-dispatch-macro-character #\# #\c))) (set-dispatch-macro-character #\# #\C (lambda (s c n) (list :wrapped (funcall old s c n)))) (values (read-from-string "#c(1 2)")))
