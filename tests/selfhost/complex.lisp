;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.abi)

(defun double-words (x)
  (multiple-value-list (egcl.xc::binary64-bits x)))

(defun ratio-parts (x)
  (let ((z (complex x 3)))
    (values (complexp z) (eql x (realpart z)) (imagpart z)
            (eql x (complex x 0)))))

(defmacro folded-complex ()
  (let ((x (complex 3 4)))
    (list 'quote (list (typep x 'complex) (realpart x) (imagpart x)))))

(defun main ()
  (let* ((h (make-hash-table :test 'eql))
         (s (egcl.xc::binary32-value #x80000000))
         (d (egcl.xc::binary64-value #x12345678 #x3ff00001))
         (z (complex d s))
         (a (complex 16777219 s))
         (b (complex d -4611686018427387904)))
    (setf (gethash z h) :hit)
    (dotimes (i 4) (make-array 8192))
    (values (folded-complex)
            (list (complex 0) (complex -3 0) (realpart 7) (imagpart 7)
                  (typep (complex 4 2) 'complex) (complexp 4) (complexp (list 1 2)))
            (double-words (realpart z)) (double-words (imagpart z))
            (egcl.xc::binary32-bits (realpart a)) (egcl.xc::binary32-bits (imagpart a))
            (double-words (imagpart b)) (double-words (imagpart d))
            (complexp (complex s)) (egcl.xc::binary32-bits (imagpart (complex s)))
            (eql (complex 1 2) (complex 1 2)) (eql (complex 1 2) (complex 2 1))
            (gethash (complex (egcl.xc::binary64-value #x12345678 #x3ff00001) s) h)
            (eql z (complex d 0)))))
