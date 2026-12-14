;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Hosts without SBCL use the portable float and UTF-8 encoders in the
;;; bootstrap world. They must agree with SBCL bit for bit, including
;;; subnormals and signed zero.
(load "../../compiler/bootstrap/world.lisp")
(in-package #:egcl.xc)

(let ((doubles (list 0d0 -0d0 1d0 -1d0 0.1d0 pi least-positive-double-float
                     least-negative-double-float most-positive-double-float
                     least-positive-normalized-double-float (* 3 least-positive-double-float)))
      (singles (list 0f0 -0f0 1f0 0.1f0 least-positive-single-float most-negative-single-float
                     least-positive-normalized-single-float (* 5 least-positive-single-float)))
      (*random-state* (sb-ext:seed-random-state 42)))
  (dotimes (i 4000)
    (push (* (if (evenp i) 1 -1) (random 1d0) (expt 10d0 (- (random 600) 300))) doubles)
    (push (* (if (evenp i) 1 -1) (random 1f0) (expt 10f0 (- (random 70) 35))) singles))
  (dolist (x doubles)
    (let ((bits (ldb (byte 64 0) (sb-kernel:double-float-bits x))))
      (assert (= bits (ieee-bits x 53 11) (host-double-float-bits x)))
      (assert (eql x (ieee-float bits 53 11 'double-float)))
      (assert (eql x (host-make-double-float bits)))))
  (dolist (x singles)
    (let ((bits (ldb (byte 32 0) (sb-kernel:single-float-bits x))))
      (assert (= bits (ieee-bits x 24 8) (host-single-float-bits x)))
      (assert (eql x (ieee-float bits 24 8 'single-float)))
      (assert (eql x (host-make-single-float bits)))))
  (assert (handler-case (progn (ieee-float #x7ff0000000000000 53 11 'double-float) nil)
            (error () t)))
  (dolist (s (list "" "ascii" (coerce (mapcar #'code-char '(#xe9 #x3bb #xffff #x10000 #x10ffff))
                                      'string)))
    (assert (equalp (host-utf-8-octets s)
                    (sb-ext:string-to-octets s :external-format :utf-8))))
  (assert (equal (catch 'outside (host-toplevel (lambda () (throw 'outside :passed)))) :passed))
  (format t "Portable host encodings match SBCL.~%"))
