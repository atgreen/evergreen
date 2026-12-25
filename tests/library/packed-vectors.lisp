;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun packed-probe (ty low high bad) (let* ((v (make-array 9 :element-type ty :initial-element low)) (w (make-array 2 :element-type ty :displaced-to v :displaced-index-offset 6)) (a (make-array '(2 3) :element-type ty :initial-element low)) (b (make-array 1 :element-type ty :initial-element low :adjustable t :fill-pointer 1))) (setf (aref w 1) high (aref a 1 2) high) (vector-push-extend high b) (list (typep v (list 'simple-array ty '(9))) (typep w (list 'simple-array ty '(*))) (every (lambda (x) (equal (array-element-type x) (upgraded-array-element-type ty))) (list v w a b (copy-seq b) (subseq v 1) (map (list 'vector ty) #'identity v) (coerce (list low high) (list 'simple-array ty '(*))))) (aref v 7) (aref v 8) (row-major-aref a 5) (vector-pop b) (handler-case (setf (aref v 7) bad) (type-error () :bad)) (aref v 7) (handler-case (aref w 2) (type-error () :bounds)))))
(packed-probe '(signed-byte 8) -128 127 128)
(packed-probe '(unsigned-byte 32) 0 4294967295 -1)
(packed-probe '(signed-byte 32) -2147483648 2147483647 2147483648)
(packed-probe '(unsigned-byte 64) 0 18446744073709551615 18446744073709551616)
(packed-probe '(signed-byte 64) -9223372036854775808 9223372036854775807 -9223372036854775809)
(packed-probe 'single-float -0.25f0 1.5f0 3d0)
(packed-probe 'fixnum -234567 765432 :bad)
(packed-probe '(unsigned-byte 7) 0 127 128)
(packed-probe '(unsigned-byte 15) 0 32767 32768)
(packed-probe '(unsigned-byte 31) 0 2147483647 2147483648)
(packed-probe '(unsigned-byte 62) 0 4611686018427387903 4611686018427387904)
(packed-probe '(unsigned-byte 63) 0 9223372036854775807 9223372036854775808)
