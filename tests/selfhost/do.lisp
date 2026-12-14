;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (values
   (do ((x 1 (+ x 1)) (y 0 x)) ((= x 4) y))
   (do* ((x 1 (+ x 1)) (y x x)) ((= x 4) y))
   (let ((x 7)) (do ((x 1) (y x)) (t (+ x y))))
   (do* ((x 1) (y x)) (t (+ x y)))
   (do ((x 0 (1+ x)) result (flag t nil)) ((= x 2) result)
     (declare (ignorable flag))
     (go record)
     (return 10)
     record
     (push flag result))
   (do () (nil) (return 11))
   (do () (t))
   (let ((x 0) (y 1)) (setq x y y (1+ x)) (list x y))
   (let ((box (list 0))) (symbol-macrolet ((slot (car box))) (setq slot 4)) box)
   (setq)
   (multiple-value-list (do () (t (values 5 6))))))
