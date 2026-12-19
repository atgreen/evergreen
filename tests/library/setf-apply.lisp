;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; (SETF (APPLY #'F ...)) (CLHS 5.1.2.5): AREF, BIT and SBIT, and any F with a SETF function.
(let ((a (make-array 3 :initial-element 0))) (list (setf (apply #'aref a (list 1)) 9) a))
(let ((a (make-array '(2 3) :initial-element 0))) (setf (apply #'aref a 1 '(2)) :x) a)
(let ((a (make-array '(2 2) :initial-element 0)) (i '(0 1))) (incf (apply #'aref a i) 5) (incf (apply #'aref a i)) a)
(let ((b (make-array 4 :element-type 'bit :initial-element 0))) (setf (apply #'bit b '(2)) 1) b)
(let ((b (make-array '(2 2) :element-type 'bit :initial-element 0))) (setf (apply #'sbit b '(1 1)) 1) b)
(let ((a (make-array 2 :initial-element 0))) (setf (apply #'aref (list a 0)) 7) a)
(defun sa-get (list i) (nth i list))
(defun (setf sa-get) (new list i) (setf (nth i list) new))
(let ((l (list 1 2 3))) (list (setf (apply #'sa-get l '(2)) :c) l))
(let ((l (list 1 2 3)) (n 0)) (setf (apply #'sa-get (progn (incf n) l) (list (incf n))) n) (list n l))
