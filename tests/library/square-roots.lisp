;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(mapcar #'sqrt '(0d0 -0d0 0.0 -0.0 1d0 2d0 4d0 2.0 9 1/4 -4 -4d0 #c(3d0 4d0)))
(mapcar (lambda (x) (float-sign (sqrt x))) '(0d0 -0d0 0.0 -0.0))
(mapcar (lambda (x) (multiple-value-list (integer-decode-float (sqrt x)))) (list least-positive-double-float least-positive-normalized-double-float most-positive-double-float least-positive-single-float most-positive-single-float))
(handler-case (sqrt 'bad) (type-error () :type-error))
(mapcar (lambda (x) (expt x 0.5d0)) '(2 2.0 2d0 1/4 0))
(list (expt 2d0 0.5) (expt 2 0.5) (expt 2d0 1/2) (expt 2 1/2))
