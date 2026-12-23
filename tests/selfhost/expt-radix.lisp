;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun check-powers (base minimum)
    (let ((limit (expt base 8)))
      (list limit (expt 0 0) (expt 0 3) (expt -2 61) (expt -2 -3) (denominator (expt -2 -3))
            (numerator (expt (/ 2 3) -2)) (expt minimum 1) (expt -1 minimum)
            (format nil "~A~36R~@[~A~]~@[.~A~]" "tmp-" (1- limit) nil "fasl")
            (format nil "~2r ~16R ~36R ~X" -6 minimum 0 -255)))))
(defmacro compiled-powers () (list 'quote (check-powers 36 -4611686018427387904)))
(defun main ()
  (values (compiled-powers) (check-powers 36 -4611686018427387904) (expt -2 -3) (expt (/ 2 3) -2)))
