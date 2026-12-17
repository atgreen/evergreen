;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; The standard float constants, compared bit for bit, and their defining properties.
(mapcar (lambda (x) (multiple-value-list (integer-decode-float x)))
        (list most-positive-single-float least-positive-single-float least-positive-normalized-single-float
              most-negative-single-float least-negative-single-float least-negative-normalized-single-float
              single-float-epsilon single-float-negative-epsilon))
(mapcar (lambda (x) (multiple-value-list (integer-decode-float x)))
        (list most-positive-double-float least-positive-double-float least-positive-normalized-double-float
              most-negative-double-float least-negative-double-float least-negative-normalized-double-float
              double-float-epsilon double-float-negative-epsilon))
(list (= most-positive-short-float most-positive-single-float) (= least-positive-short-float least-positive-single-float)
      (= short-float-epsilon single-float-epsilon) (= short-float-negative-epsilon single-float-negative-epsilon))
(list (= most-positive-long-float most-positive-double-float) (= least-positive-long-float least-positive-double-float)
      (= long-float-epsilon double-float-epsilon) (= long-float-negative-epsilon double-float-negative-epsilon))
(multiple-value-list (integer-decode-float pi))
(list (typep pi 'double-float) (typep single-float-epsilon 'single-float) (typep double-float-epsilon 'double-float))
(list (/= (+ 1d0 double-float-epsilon) 1d0) (= (+ 1d0 (/ double-float-epsilon 2)) 1d0)
      (/= (- 1d0 double-float-negative-epsilon) 1d0)
      (/= (+ 1f0 single-float-epsilon) 1f0) (/= (- 1f0 single-float-negative-epsilon) 1f0))
(list (>= array-rank-limit 8) (integerp array-rank-limit))
(every #'constantp '(pi array-rank-limit most-positive-double-float least-negative-normalized-single-float
                     long-float-negative-epsilon short-float-epsilon))
