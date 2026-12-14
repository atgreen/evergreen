;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun seven (a b c d e f g)
  (values g a b c d e f))

(defun eight (a b c d e f g h)
  (declare (type fixnum h))
  (values h g f e d c b a))

(defun forward (x)
  (seven x 2 3 4 5 6 7))

(defun scalar (x)
  (+ x (seven 1 2 3 4 5 6 x)))

(defun spread (x)
  (apply #'seven 1 2 (list 3 4 5 6 x)))

(defun collect-eight (x)
  (multiple-value-call #'eight (values 1 2 3 4 5) (values 6 7 x)))

(defun short ()
  (eight 1 2 3 4 5 6 7))

(defun excess ()
  (seven 1 2 3 4 5 6 7 8))
