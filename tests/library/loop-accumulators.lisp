;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; SUM and COUNT are visible before the first accumulation.
(loop for i from 1 to 3 collect (list total hits) into rows
      sum i into total count (oddp i) into hits finally (return rows))
(loop for x in '() sum x into n of-type double-float finally (return n))
(loop with zero of-type double-float repeat 2
      finally (return (list (zerop zero) (typep zero 'double-float))))
(loop for i from 1 to 3 append (list i (- i)) nconc (list (* i i)))
(loop for x in '(3 -7 8 1) minimize x into lo maximize x into hi
      finally (return (list lo hi)))

;;; The bound and stride see the outer variable and run once.
(let ((i 20) (calls 0))
  (loop for i from 1 below (progn (incf calls) (- i 10))
        by (progn (incf calls) (- i 17))
        collect i into items finally (return (list items calls))))

;;; A closure finishes its lexical loop even when called inside another.
(let ((count 0))
  (loop repeat 3
        do (let ((done (lambda () (loop-finish))))
             (loop repeat 5 do (incf count) (funcall done)))
        finally (incf count 10))
  count)
(let ((count 0))
  (loop repeat 3 do (unwind-protect (loop-finish) (incf count))
        finally (incf count 10))
  count)
