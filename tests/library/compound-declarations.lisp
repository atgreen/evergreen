;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; A type specifier as the declaration identifier abbreviates TYPE
;;; (CLHS 3.3.3), compound specifiers included.
(defun range (x) (declare ((integer 0 25) x)) (* x 2))
(defun maybe (x) (declare ((or null fixnum) x)) (if x (1+ x) :none))
(defun total (v) (declare ((simple-array fixnum (*)) v)) (reduce #'+ v))
(defun small (x y z) (declare ((mod 8) x) ((member :a :b) y) ((and fixnum (satisfies evenp)) z)) (list x y z))
(list (range 12) (maybe nil) (maybe 4) (total (make-array 3 :element-type 'fixnum :initial-contents '(1 2 3))) (small 7 :b 4))
(let ((n 3)) (declare ((integer 0 10) n) ((not null) n)) (+ n 1))
(funcall (lambda (s) (declare ((vector character) s) (string s)) (length s)) "abc")
(let ((three 3)) (declare ((eql 3) three)) (list three))
;;; A free type declaration need not name a local binding.
(funcall (compile nil '(lambda (x) (declare (type (simple-array t nil) r)) x)) 42)
(locally (declare (type integer unused)) :ok)
