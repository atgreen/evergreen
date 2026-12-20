;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; LOOP FOR bounds may be any reals (CLHS 6.1.2.1.1).
(loop for x from 1.0 to 5.0 count x)
(loop for x from 1 to 3.5 collect x)
(loop for x from 10 downto 7.5 collect x)
(loop for x from 1/2 below 3 by 1/2 collect x)
(loop for x from 0.5d0 above -1 by 0.5d0 collect x)
(loop for i from 0 below 5 sum i)
(loop for i from (expt 2 64) to (+ (expt 2 64) 2) collect i)
(loop for i from -3 upto -1 collect i)

;;; WHILE must test the primary value and keep all effects in order.
(let ((i 0) (tests 0))
  (loop while (< (progn (incf tests) i) 5) do (incf i))
  (list i tests))
(let ((i 0))
  (loop while (values (< i 9/2) nil) do (incf i))
  i)
(let ((i 0))
  (declare (notinline <))
  (loop while (< i 8) do (incf i))
  i)
(let ((i 0))
  (handler-case (loop while (< i (if (zerop i) 9 'bad)) do (incf i))
    (type-error () (list :invalid i))))
