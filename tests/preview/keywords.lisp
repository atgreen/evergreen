;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun probe (base &optional (offset 1) &rest all
              &key (x (+ base offset) xp) ((:second y) (if xp x (+ x 2)) yp)
              &aux (sum (+ x y)))
  (values x xp y yp sum all))

(defun strict (&key x) x)
(defun permissive (&key x &allow-other-keys) x)
(defun empty (&key) 42)
(defun other (&key ((:allow-other-keys value) 4)) value)
(defun named (&key ((custom argument) 9)) argument)
(defun main ()
  (multiple-value-call #'values
    (probe 3)
    (apply #'probe 1 2 (list :second 9 :x 7 :x 8))
    (probe 0 1 :x 0)
    (strict :x nil :x 2)
    (permissive :other 1 :x 5)
    (strict :z 3 :allow-other-keys t :allow-other-keys nil :x 6)
    (empty :allow-other-keys nil)
    (other :allow-other-keys 8 :unknown nil)
    (named 'custom 12)))

(defun bad-odd () (permissive :x))
(defun bad-key () (strict :x 2 :unknown nil))
(defun bad-allow () (empty :other 1 :allow-other-keys nil :allow-other-keys t))

(defun supplied (&key (x 3 xp) (y (if xp x 7) yp))
  (values x xp y yp))
(defun fast ()
  (multiple-value-call #'values
    (supplied :x nil :x 4)
    (supplied :y 0)
    (supplied :y 1 :x 4 :y 3 :x 2)))
