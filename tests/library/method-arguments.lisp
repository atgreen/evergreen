;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (defgeneric original-x (x) (:method ((x cons)) (let ((x :shadowed)) (declare (ignore x)) (call-next-method))) (:method (x) x)) (original-x '(ok)))
(let ((x 0)) (defmethod scoped-value ((x (eql (incf x)))) x) (list x (scoped-value 1) (scoped-value 1)))
(progn (define-method-combination inspect-args () ((methods *)) (:arguments a &optional (b :default bp) &rest tail &key (c :none cp)) `(list ,a ,b ,bp ,tail ,c ,cp (call-method ,(first methods)))) t)
(progn (defgeneric inspect-call (x &optional y &key c) (:method-combination inspect-args) (:method (x &optional y &key c) :called)) t)
(list (inspect-call nil) (inspect-call 1 nil) (inspect-call 1 2 :c nil))
