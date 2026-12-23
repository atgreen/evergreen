;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(list (coerce 0 '(complex single-float)) (coerce 1/2 '(complex double-float)) (coerce #c(2 3) '(complex float)) (coerce #c(1f0 -0f0) '(complex double-float)))
(mapcar #'sqrt '(#c(0.0 0.0) #c(0d0 -0d0) #c(-4.0 0.0) #c(-4.0 -0.0) #c(3 4) #c(3d0 -4d0)))
(mapcar (lambda (z) (let ((q (sqrt z))) (and (plusp (realpart q)) (< (abs (- (/ (* q q) z) 1)) 1d-12)))) '(#c(1d300 2d300) #c(-1d-300 -2d-300)))
(mapcar (lambda (z) (let ((w (log z))) (list (zerop (realpart w)) (float-sign (imagpart w)) (round (/ (abs (imagpart w)) pi))))) '(#c(-1.0 0.0) #c(-1.0 -0.0) #c(-1d0 0d0) #c(-1d0 -0d0)))
(mapcar (lambda (z) (let ((w (log z))) (list (< (abs (- (realpart w) (log 5d0))) 1d-12) (< (abs (- (imagpart w) (phase z))) 1d-12)))) '(#c(3d0 4d0) #c(-3d0 -4d0)))
(list (atan -0d0) (atan -0.0 1.0) (atan 0.0 1.0) (plusp (atan 1d300 1d-300)))
