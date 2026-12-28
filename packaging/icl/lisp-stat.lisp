;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; What Lisp-Stat needs from libraries that cannot run in a web browser.

;;; Cephes is a C library, of which Lisp-Stat's distributions call the inverses
;;; of two integrals. Dexador and drakma use sockets: here the browser fetches.
;;; Duologue asks questions on a terminal.

;;; ─────────────────────────────────────────────────────────────────────────────
;;; HTTP
;;; ─────────────────────────────────────────────────────────────────────────────

(cl:in-package #:icl-web)

(defun fetch (url)
  "The body of URL as octets, and its HTTP status."
  (let ((answer (handler-case (egcl-js:js-call (egcl-js:js-eval "iclFetch") url)
                  (error ()
                    (error "The browser could not fetch ~A. A web page can only read ~
                            another site's files if that site allows it (CORS)." url)))))
    (values (egcl-js:js-octets (egcl-js:js-ref answer "body"))
            (egcl-js:js-ref answer "status"))))

(defun fetch-text (url)
  (multiple-value-bind (octets status) (fetch url)
    (unless (eql status 200) (error "Fetching ~A failed: HTTP ~A" url status))
    (flexi-streams:octets-to-string octets)))

(defpackage #:drakma (:use #:cl) (:export #:http-request))
(defun drakma:http-request (url &key force-binary connection-timeout)
  "Only ICL uses this, and always asks for octets."
  (declare (ignore force-binary connection-timeout))
  (fetch url))

(defpackage #:dexador (:use) (:nicknames #:dex) (:export #:get))
(defun dexador:get (url &key want-stream)
  (let ((text (fetch-text url)))
    (if want-stream (make-string-input-stream text) text)))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Questions
;;; ─────────────────────────────────────────────────────────────────────────────

(defpackage #:duologue (:use #:cl) (:export #:say #:prompt))
(defun duologue:say (control &rest arguments)
  (format *query-io* "~&~?~%" control arguments))
(defun duologue:prompt (&rest arguments)
  (declare (ignore arguments))
  (error "ICL in the browser cannot ask for a value in a restart."))

;;; ─────────────────────────────────────────────────────────────────────────────
;;; Inverses of the incomplete gamma and beta integrals
;;; ─────────────────────────────────────────────────────────────────────────────

(defpackage #:cephes (:use #:cl) (:export #:erf #:igami #:incbi))
(in-package #:cephes)

(defun log-gamma (x)
  "The logarithm of gamma at X > 0, by Lanczos's approximation."
  (declare (double-float x))
  (if (< x 0.5d0)
      ;; Reflection.
      (- (log (/ pi (sin (* pi x)))) (log-gamma (- 1 x)))
      (let* ((x (- x 1)) (tail (+ x 7.5d0))
             (sum (loop for c in '(676.5203681218851d0 -1259.1392167224028d0 771.32342877765313d0
                                   -176.61502916214059d0 12.507343278686905d0
                                   -0.13857109526572012d0 9.9843695780195716d-6
                                   1.5056327351493116d-7)
                        for k from 1
                        sum (/ c (+ x k)) into sum
                        finally (return (+ 0.99999999999980993d0 sum)))))
        (+ (* 0.5d0 (log (* 2 pi))) (* (+ x 0.5d0) (log tail)) (- tail) (log sum)))))

(defun continued-fraction (first term)
  "FIRST + a1/(b1 + a2/(b2 + ...)), where TERM gives a and b of an index (Lentz)."
  (flet ((nonzero (x) (if (< (abs x) 1d-300) 1d-300 x)))
    (let* ((f (nonzero first)) (c f) (d 0d0))
      (loop for i from 1 to 10000
            do (multiple-value-bind (a b) (funcall term i)
                 (setf d (/ (nonzero (+ b (* a d))))
                       c (nonzero (+ b (/ a c))))
                 (let ((step (* c d)))
                   (setf f (* f step))
                   (when (< (abs (- step 1)) 1d-16) (return)))))
      f)))

(defun power-exp (exponent)
  (if (< exponent -745d0) 0d0 (exp exponent)))

(defun gamma-integrals (a x)
  "The regularized lower and upper incomplete gamma integrals."
  (if (<= x 0)
      (values 0d0 1d0)
      (let ((front (power-exp (- (* a (log x)) x (log-gamma a)))))
        (if (< x (+ a 1))
            (let ((lower (* front (loop with term = (/ a) for n from 1 to 10000
                                        sum term into sum
                                        do (setf term (/ (* term x) (+ a n)))
                                        until (< term (* sum 1d-17))
                                        finally (return sum)))))
              (values lower (- 1 lower)))
            (let ((upper (/ front (continued-fraction
                                   (+ x 1 (- a))
                                   (lambda (i) (values (* (- i) (- i a)) (+ x (* 2 i) 1 (- a))))))))
              (values (- 1 upper) upper))))))

(defun beta-integral (a b x)
  "The regularized incomplete beta integral."
  (cond ((<= x 0) 0d0)
        ((>= x 1) 1d0)
        ((> x (/ (+ a 1) (+ a b 2))) (- 1 (beta-integral b a (- 1 x))))
        (t (/ (power-exp (+ (- (log-gamma (+ a b)) (log-gamma a) (log-gamma b))
                            (* a (log x)) (* b (log (- 1 x)))))
              a
              (continued-fraction
               1d0
               (lambda (i)
                 (let ((m (floor i 2)))
                   (values (if (evenp i)
                               (/ (* m (- b m) x) (* (+ a (* 2 m) -1) (+ a (* 2 m))))
                               (- (/ (* (+ a m) (+ a b m) x)
                                     (* (+ a (* 2 m)) (+ a (* 2 m) 1)))))
                           1d0))))))))

(defun invert (function low high)
  "Where the increasing FUNCTION crosses zero between LOW and HIGH."
  (loop repeat 2200
        ;; Halve the exponent's range first, so that a tiny answer is as exact.
        for middle = (if (and (> low 0) (> high (* 4 low)))
                         (* (sqrt low) (sqrt high))
                         (+ low (* 0.5d0 (- high low))))
        until (or (<= middle low) (>= middle high))
        do (if (minusp (funcall function middle)) (setf low middle) (setf high middle))
        finally (return high)))

(defun igami (a p)
  "The x at which the regularized lower incomplete gamma integral of A is P."
  (let ((a (float a 1d0)) (p (float p 1d0)))
    (assert (and (plusp a) (<= 0 p) (< p 1)) (a p))
    (if (zerop p)
        0d0
        (let ((high (loop for x = (+ a 1) then (* 2 x)
                          when (>= (gamma-integrals a x) p) return x)))
          (invert (if (< p 0.5d0)
                      (lambda (x) (- (gamma-integrals a x) p))
                      ;; The upper integral keeps the digits near 1.
                      (lambda (x) (- (- 1 p) (nth-value 1 (gamma-integrals a x)))))
                  least-positive-normalized-double-float high)))))

(defun incbi (a b y)
  "The x at which the regularized incomplete beta integral of A and B is Y."
  (let ((a (float a 1d0)) (b (float b 1d0)) (y (float y 1d0)))
    (assert (and (plusp a) (plusp b) (<= 0 y 1)) (a b y))
    (cond ((zerop y) 0d0)
          ((= y 1) 1d0)
          (t (invert (lambda (x) (- (beta-integral a b x) y))
                     least-positive-normalized-double-float 1d0)))))

(defun erf (x)
  (let ((value (gamma-integrals 0.5d0 (float (* x x) 1d0))))
    (if (minusp x) (- value) value)))
