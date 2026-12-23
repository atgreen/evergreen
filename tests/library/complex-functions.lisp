;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(list (coerce 0 '(complex single-float)) (coerce 1/2 '(complex double-float)) (coerce #c(2 3) '(complex float)) (coerce #c(1f0 -0f0) '(complex double-float)))
(mapcar #'sqrt '(#c(0.0 0.0) #c(0d0 -0d0) #c(-4.0 0.0) #c(-4.0 -0.0) #c(3 4) #c(3d0 -4d0)))
(mapcar (lambda (z) (let ((q (sqrt z))) (and (plusp (realpart q)) (< (abs (- (/ (* q q) z) 1)) 1d-12)))) '(#c(1d300 2d300) #c(-1d-300 -2d-300)))
(mapcar (lambda (z) (let ((w (log z))) (list (zerop (realpart w)) (float-sign (imagpart w)) (round (/ (abs (imagpart w)) pi))))) '(#c(-1.0 0.0) #c(-1.0 -0.0) #c(-1d0 0d0) #c(-1d0 -0d0)))
(mapcar (lambda (z) (let ((w (log z))) (list (< (abs (- (realpart w) (log 5d0))) 1d-12) (< (abs (- (imagpart w) (phase z))) 1d-12)))) '(#c(3d0 4d0) #c(-3d0 -4d0)))
(list (atan -0d0) (atan -0.0 1.0) (atan 0.0 1.0) (plusp (atan 1d300 1d-300)))

;;; Integer powers are exact on complex rationals, including reciprocals.
(mapcar (lambda (n) (expt #c(1/2 1/3) n)) '(-3 -1 0 1 2 3))
(list (expt #c(0 2) 2) (expt #c(1 1) -2) (expt #c(0 1) -101))
(mapcar (lambda (base) (expt base 0)) '(#c(1 2) #c(0.0 0.0) #c(1d0 2d0)))
(mapcar (lambda (power) (expt 0 power)) '(1/2 2 #c(2 1) #c(2f0 1f0) #c(2d0 1d0)))
(mapcar (lambda (x) (let ((y (exp x))) (list (type-of (realpart y)) (< (abs (- (log y) x)) 1e-5)))) '(#c(1 2) #c(-2.0 1.0) #c(1d0 -3d0)))
(let ((root (expt -8 1/3))) (list (plusp (realpart root)) (plusp (imagpart root)) (< (abs (+ 8 (expt root 3))) 1e-5)))
(let ((z (expt #c(3 4) #c(1d0 2d0)))) (list (type-of (realpart z)) (< (abs (- z (exp (* #c(1d0 2d0) (log #c(3d0 4d0)))))) 1d-12)))
(mapcar (lambda (base) (let ((r (expt base 0.5d0))) (list (float-sign (imagpart r)) (< (abs (- r (sqrt base))) 1d-12)))) '(#c(-4d0 0d0) #c(-4d0 -0d0)))

;;; Check component values against the exponential identities independently
;;; of the real and imaginary formulas used by the trigonometric functions.
(defun trig-near (x y) (< (abs (- x y)) (* 2d-13 (max 1d0 (abs y)))))
(mapcar (lambda (z)
          (let* ((u (* #c(0 1) z)) (a (exp u)) (b (exp (- u))) (c (exp z)) (d (exp (- z))))
            (list (trig-near (sin z) (/ (- a b) #c(0 2)))
                  (trig-near (cos z) (/ (+ a b) 2))
                  (trig-near (tan z) (/ (sin z) (cos z)))
                  (trig-near (sinh z) (/ (- c d) 2))
                  (trig-near (cosh z) (/ (+ c d) 2))
                  (trig-near (tanh z) (/ (sinh z) (cosh z))))))
        '(#c(0.5d0 0.25d0) #c(-3d0 2d0) #c(2d0 -3d0) #c(-1d0 -4d0)))
(mapcar (lambda (z) (mapcar (lambda (f) (funcall f z)) '(sin cos tan sinh cosh tanh)))
        '(#c(0.0 0.0) #c(-0d0 -0d0) #c(-0.0 0.0) #c(0d0 -0d0)))
(list (imagpart (tan #c(1d0 1000d0))) (realpart (tanh #c(-1000d0 1d0))) (plusp (sinh 710d0)) (minusp (sinh -710d0)))
(mapcar (lambda (f) (type-of (imagpart (funcall f #c(1/3 1/4))))) '(sin cos tan sinh cosh tanh))

;;; Verify all quadrants, continuity at the branch points and result formats.
(mapcar (lambda (z)
          (list (trig-near (sin (asin z)) z) (trig-near (cos (acos z)) z)
                (trig-near (tan (atan z)) z) (trig-near (sinh (asinh z)) z)
                (trig-near (cosh (acosh z)) z) (trig-near (tanh (atanh z)) z)))
        '(#c(0.25d0 0.5d0) #c(-2d0 3d0) #c(2d0 -3d0) #c(-1d0 -4d0)
          #c(1d0 1d-8) #c(1d-8 -1d0)))
(mapcar (lambda (f) (type-of (imagpart (funcall f #c(1/3 1/4))))) '(asin acos atan asinh acosh atanh))
(mapcar (lambda (f) (mapcar (lambda (x) (float-sign (imagpart (funcall f x)))) '(-2d0 2d0))) '(asin acos))
(let ((z #c(1d0 1d-100))) (list (plusp (imagpart (asin z))) (plusp (realpart (acos z))) (plusp (realpart (acosh z)))))
(mapcar (lambda (x) (list (< (abs (- (asinh x) (+ (log x) (log 2d0)))) 1d-12)
                           (< (abs (- (acosh x) (+ (log x) (log 2d0)))) 1d-12)))
        '(1d160 1d300))
(let* ((tiny least-positive-double-float) (z (complex 1d0 tiny)) (root (sqrt tiny)))
  (list (trig-near (/ (imagpart (asin z)) root) 1d0)
        (trig-near (/ (realpart (acos z)) root) 1d0)
        (trig-near (/ (realpart (acosh z)) root) 1d0)))
