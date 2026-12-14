;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun main (a &optional (b (+ a 1) bp) (c (if bp b 44) cp) &aux (d (+ a b)))
  (values a b bp c cp d))

(defun tick ()
  (declare (special counter))
  (setf counter (+ counter 1)))

(defun collect-args (&optional (x (tick) xp) (y (if xp (tick) x) yp) z)
  (declare (special x xp))
  (values x xp y yp z))

(defun exercise ()
  (let ((counter 0))
    (declare (special counter))
    (multiple-value-bind (a b c d e) (collect-args)
      (multiple-value-bind (f g h i j) (apply #'collect-args (list nil))
        (multiple-value-bind (k l m n o)
            (multiple-value-call #'collect-args (values 7 8) (values 9))
          (values a b c d e f g h i j k l m n o counter))))))

(defun bad-short () (main))
(defun bad-long () (apply #'main (list 1 2 3 4)))

(defun across (a b c d e &optional (f a fp) (g f gp) (h g hp))
  (dotimes (i 2) (setf b (+ b 1)))
  (values b c d e f fp g gp h hp))

(defun nested ()
  (multiple-value-bind (b c d e f fp g gp h hp) (across 1 2 3 4 5 6 7)
    (values b c d e f fp g gp h hp)))
