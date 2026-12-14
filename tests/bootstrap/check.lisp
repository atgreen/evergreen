;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:eg2.bootstrap.corpus)
(assert (not (fboundp 'phase-only)))
(assert (equal (run) '(91 10 6 7 11 16 9 t :caught 2 1)))
(assert (equal (macroexpand-1 '(offset x)) '(+ x 3)))
(let ((fn (compiler-macro-function 'how-many))
      (dynamic '(how-many #'oddp xs))
      (constant '(how-many #'oddp '(1 2 3))))
  (assert (equal (funcall fn '(funcall #'how-many #'oddp '(1 2 3)) nil)
                 '(count-if #'oddp '(1 2 3))))
  (assert (eq dynamic (funcall fn dynamic nil)))
  (assert (equal (funcall fn constant nil) '(count-if #'oddp '(1 2 3)))))
(format t "Macro corpus passed.~%")
