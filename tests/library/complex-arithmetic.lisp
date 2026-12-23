;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(list (+ #c(1 2) #c(3 -2)) (- #c(4 2) #c(3 2)) (* #c(1 2) #c(1 -2)))
(list (+ #c(1/2 3/4) 1/6) (- 3 #c(1/2 3/4)) (- #c(1 2)) (* #c(1/2 3/4) #c(2/3 3/5)))
(let ((z (complex (ash 1 80) (ash 1 75)))) (list (+ z z) (- z z) (* z (conjugate z))))
(list (+ 1d0 #c(2 3)) (- #c(1.0 2.0) #c(1d0 3d0)) (* #c(1 2) #c(1.0 -2.0)))
(let ((z #c(-0d0 0d0))) (list (eql (- (- z)) z) (eql (+ z) z) (eql (* z 1) z)))
(mapcar (lambda (f) (handler-case (funcall f #c(1 2) 'x) (type-error () :bad))) (list #'+ #'- #'*))
(list (/ #c(1 2)) (/ #c(1 2) #c(1 -2)) (/ #c(1 2) 2) (/ 1/4 #c(1/2 1/2)))
(let ((z (complex (ash 1 80) (ash 1 75)))) (list (/ z z) (* z (/ z))))
(list (/ #c(2.0 3.0) 2d0) (/ #c(1d300 1d300) #c(1d300 1d300)) (/ #c(1d-300 1d-300) #c(1d-300 1d-300)))
(handler-case (/ #c(1 2) 0) (division-by-zero () :zero))
;;; Preserve the sign of a zero component on both sides of a branch cut.
(list (/ #c(-0d0 -0d0) #c(1d0 1d0)) (/ #c(-0.0 0.0) #c(1.0 -1.0)) (/ 1 #c(-1d0 0d0)))
(mapcar (lambda (z) (/ z z)) '(#c(-2d0 1d0) #c(1d0 -2d0) #c(1.0 -1.0) #c(-1.0 1.0)))
