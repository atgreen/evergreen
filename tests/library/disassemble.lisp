;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; CL:DISASSEMBLE accepts every designator, prints a listing that ends in a return, and returns NIL.
;; Returning X as well prevents SBCL on AArch64 from tail-branching to
;; the generic multiplier, which would leave no RET in this function.
(defun disassemble-test-a (x) (values (* x 5) x))
(defun (setf disassemble-test-b) (v x) (setf (car x) v))
(defmacro disassemble-test-m (x) x)
(defun disassemble-listing (fn) (with-output-to-string (*standard-output*) (disassemble fn)))
(defun disassemble-returns-p (fn) (not (null (search "RET" (string-upcase (disassemble-listing fn))))))
(let ((result :unset)) (with-output-to-string (*standard-output*) (setq result (disassemble 'disassemble-test-a))) result)
(disassemble-returns-p 'disassemble-test-a)
(disassemble-returns-p #'disassemble-test-a)
(disassemble-returns-p '(lambda (y) (car y)))
(disassemble-returns-p (lambda (y) (cdr y)))
(disassemble-returns-p '(setf disassemble-test-b))
(disassemble-returns-p 'disassemble-test-m)
(disassemble-returns-p 'car)
(handler-case (disassemble 'disassemble-test-undefined) (error () :error))
(handler-case (disassemble 3) (type-error () :type-error))
