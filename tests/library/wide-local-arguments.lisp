;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Distinct arguments expose accidental slot reuse even when the sum fits.
(loop for kind in '(flet labels) collect (let* ((n 1100) (xs (loop repeat n collect (gensym)))) (eval (list kind (list (list 'wide-sum xs (cons '+ xs))) (cons 'wide-sum (loop for i below n collect i))))))
(let ((xs (loop repeat 1050 collect (gensym)))) (eval `(let ((v 11)) (flet ((wide (a ,@xs) (setq v 9) (list a v (if (> v 0) (+ ,@xs) 0)))) (wide v ,@(loop repeat 1050 collect 1))))))
