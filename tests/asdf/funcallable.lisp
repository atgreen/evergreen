;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defclass callable-test ()
  ((label :initarg :label :accessor callable-label))
  (:metaclass egcl-ext:funcallable-standard-class))

(let ((p (make-instance 'callable-test :label "L")))
  (assert (and (functionp p) (typep p 'function) (typep p 'callable-test)))
  (assert (eq (class-of p) (find-class 'callable-test)))
  (assert (eq (class-of (class-of p)) (find-class 'egcl-ext:funcallable-standard-class)))
  (assert (handler-case (funcall p) (type-error () t)))
  (egcl-ext:set-funcallable-instance-function p (lambda (x &key (bump 0)) (+ x bump)))
  (assert (= (apply p '(5 :bump 2)) 7))
  (assert (equal (callable-label p) "L"))
  (setf (callable-label p) "X")
  (let ((new (lambda () (values (callable-label p) 42))))
    (egcl-ext:set-funcallable-instance-function p new)
    (assert (eq (egcl-ext:funcallable-instance-function p) new))
    (assert (equal (multiple-value-list (funcall p)) '("X" 42)))
    (assert (handler-case (egcl-ext:set-funcallable-instance-function new new)
              (type-error () t)))
    (assert (handler-case (egcl-ext:set-funcallable-instance-function p 3)
              (type-error () t)))))

;; The first class test of a fresh instance reads its captured state,
;; which can still lie in the thread's unpublished cons buffer.
(assert (typep (allocate-instance (find-class 'callable-test)) 'callable-test))
