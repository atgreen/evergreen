;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun closure-probes (emit)
  (loop for base in '(540 550) for t1 in '(t nil) do
    (funcall emit base 1 3 '((1 :function 1 0) (2 :closure 2 1 0)
                              (3 :poll) (4 :return 2)) t1)
    (funcall emit (+ base 1) 1 2 '((1 :environment 1) (2 :poll) (3 :return 1 0)) t1)
    (funcall emit (+ base 2) 2 2 '((1 :save-invoke nil 0 1) (2 :return-saved)) t1)
    (funcall emit (+ base 3) 1 1 '((1 :return 0)) t1)
    (funcall emit (+ base 4) 1 3 '((1 :environment 1) (2 :bind-values 2)
                                   (3 :poll) (4 :return 1 2 0)) t1 t)))
