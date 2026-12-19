;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(restart-case (values 1 2 3) (skip () nil))
(restart-case (values) (skip () :wrong))
(restart-case (invoke-restart 'second-choice 40 2 :n 3) (first-choice () nil) (second-choice (x &optional y &key n) (values (+ x y) n)))
(let ((x 1)) (restart-case (unwind-protect (invoke-restart 'choose 7) (setf x 9)) (choose (value) (values value x (find-restart 'choose)))))
(restart-case (restart-case (invoke-restart 'inside 6) (inside (a) (invoke-restart 'outside (* 2 a)))) (outside (b) (values b :done)))
(restart-case (invoke-restart 'many 1 2 3 4 5 6 7 8) (many (&rest args) (values-list args)))
(restart-case (invoke-restart 'empty) (empty () (values)))
(restart-case (values :no-clauses))
(let ((clean nil)) (handler-case (restart-case (unwind-protect (invoke-restart 'empty 3) (setf clean t)) (empty () :wrong)) (program-error () (list :arity clean))))
(let ((x 42)) (declare (special x)) (let ((x 4)) (restart-case (invoke-restart 'repair) (repair () (declare (special x)) (values :repaired x)))))
(let ((x 4)) (restart-case (invoke-restart 'repair) (repair () (values x (incf x)))))
(restart-case (invoke-restart 'repair) (repair () "result"))
(restart-case (invoke-restart-interactively 'fix) (fix (x y) :interactive (lambda () (list 2 9)) (values (+ x y) (* x y))))
(restart-case (let ((item (find-restart 'leave))) (catch item (invoke-restart item)) :wrong) (leave () :correct))
(restart-case (let ((outer (find-restart 'leave))) (restart-case (invoke-restart outer 9) (leave (n) (list :wrong n)))) (leave (n) (list :outer n)))
(restart-bind ((jump (lambda (v) (* 2 v)))) (invoke-restart 'jump 18))
