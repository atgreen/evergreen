;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Fail beyond the first poll, once in MULSD and once in ADDSD.
(defun dot (a b)
  (declare (type (simple-array double-float (*)) a b)
           (optimize (speed 3) (safety 0)))
  (let ((sum 0d0))
    (declare (type double-float sum))
    (dotimes (i (length a) sum)
      (incf sum (* (aref a i) (aref b i))))))
(defun plus-twice (x y) (+ (+ x y) y))
(defun main ()
  (let ((a (make-array 300 :element-type 'double-float :initial-element 1d0))
        (b (make-array 300 :element-type 'double-float :initial-element 1d0)))
    (setf (aref a 257) 1d308 (aref b 257) 2d0)
    (list (handler-case (dot a b)
            (floating-point-overflow (c)
              (list (arithmetic-error-operation c) (equal (arithmetic-error-operands c) (list 1d308 2d0)))))
          (progn (setf (aref b 257) 1d0 (aref a 258) 1d308)
            (handler-case (dot a b)
              (floating-point-overflow (c)
                (list (arithmetic-error-operation c) (equal (arithmetic-error-operands c) (list 1d308 1d308))))))
          (handler-case (plus-twice 0d0 1d308)
            (floating-point-overflow (c) (arithmetic-error-operation c)))
          (plus-twice 1d0 2d0)
          (let ((saved (egcl-ext:float-traps)))
            (unwind-protect
                (progn
                  (egcl-ext:set-float-traps nil)
                  (egcl-prim:double-high (dot a b)))
              (egcl-ext:set-float-traps saved))))))
