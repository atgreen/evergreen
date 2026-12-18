;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; An unsupplied DEFTYPE &OPTIONAL or &KEY parameter defaults to *, in
;;; compiled THE forms and declarations as in TYPEP (serapeum's
;;; OCTET-VECTOR). A parameter's own default is kept.
(deftype dd-octets (&optional length) `(simple-array (unsigned-byte 8) (,length)))
(deftype dd-keyed (&key (rows 4) columns) `(simple-array (unsigned-byte 8) (,rows ,columns)))
(deftype dd-range (&optional (low 3) (high)) `(integer ,low ,high))
(defun dd-octets (n) (make-array n :element-type '(unsigned-byte 8)))
(list (length (funcall (compile nil '(lambda (x) (the dd-octets x))) (dd-octets 2))) (funcall (compile nil '(lambda (x) (declare (dd-octets x)) (length x))) (dd-octets 3)) (funcall (compile nil '(lambda (x) (declare (type (dd-octets 4) x)) (length x))) (dd-octets 4)))
(list (typep (dd-octets 5) 'dd-octets) (typep (dd-octets 5) '(dd-octets 4)) (typep (make-array '(4 2) :element-type '(unsigned-byte 8)) 'dd-keyed) (typep (make-array '(3 2) :element-type '(unsigned-byte 8)) '(dd-keyed :rows 3)))
(list (typep 7 'dd-range) (typep 2 'dd-range) (funcall (compile nil '(lambda (x) (the (dd-range 0 9) x))) 5))
(defun dd-sum (v) (declare (dd-octets v)) (reduce #'+ v))
(dd-sum (dd-octets 3))
