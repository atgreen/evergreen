;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun main ()
  (let ((a 1) (b 2) (c 3) (d 4) (order nil)
        (x (list 5)) (y (list 6)) (text "aλbc"))
    (rotatef (values a b) (values c d))
    (rotatef (car (progn (push 1 order) x))
             (car (progn (push 2 order) y))
             a)
    (rotatef (car (progn (push 3 order) x)))
    (values (list a b c d x y order) (rotatef)
            (string-upcase text :start 1 :end 3) text
            (string-upcase :|until|) (string-upcase #\a))))
