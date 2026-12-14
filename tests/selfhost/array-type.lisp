;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun array-probe (type initial)
    (let* ((steps nil)
           (a (make-array (progn (push :size steps) (list 3))
                          :element-type (progn (push :type steps) type)
                          :initial-element (progn (push :init steps) initial)
                          :adjustable t :fill-pointer 2)))
      (list steps (length a) (array-total-size a) (aref a 0) (aref a 2)
            (stringp a) (bit-vector-p a))))
  (defun probe-arrays ()
    (list (array-probe 'character #\x) (array-probe 'bit 1)
          (array-probe '(unsigned-byte 8) 255) (array-probe t :ok)
          (length (make-array '(4))) (length (make-array (list 0) :element-type 'character)))))
(defmacro array-sample () (list 'quote (probe-arrays)))
(defun main () (values (array-sample) (probe-arrays)))
