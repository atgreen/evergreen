;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Wrong argument counts to a generic function are PROGRAM-ERRORs (#781),
;;; (SETF CLASS-NAME) (#782), methods on RESTART (#917) and
;;; COMPILED-FUNCTION as a type (#801).
(progn (defgeneric cc-g1 (x)) (defmethod cc-g1 ((x t)) x)
       (defgeneric cc-g3 (x &key a)) (defmethod cc-g3 ((x t) &key a) (list x a)) t)
(flet ((kind (thunk) (handler-case (progn (funcall thunk) :no-error)
                       (program-error () :program-error) (error () :other-error))))
  (list (kind (lambda () (funcall 'cc-g1 1 2))) (kind (lambda () (funcall 'cc-g1)))
        (kind (lambda () (funcall 'cc-g3 1 :b 2))) (cc-g3 1 :a 2)
        (kind (lambda () (funcall 'cc-g3 1 :a)))))
(progn (defclass cc-c1 () ()) t)
(let ((c (find-class 'cc-c1)))
  (setf (class-name c) 'cc-c2)
  (prog1 (list (class-name c) (eq (find-class 'cc-c1 nil) c) (find-class 'cc-c2 nil))
    (setf (class-name c) 'cc-c1)))
(progn (defmethod cc-g2 ((r restart)) (list :restart (restart-name r)))
       (defmethod cc-g2 ((r t)) :other) t)
(restart-case (list (cc-g2 (find-restart 'foo)) (cc-g2 3)
                    (class-name (class-of (find-restart 'foo))) (typep (find-restart 'foo) 'restart))
  (foo () :none))
(list (multiple-value-list (subtypep 'compiled-function 'function))
      (typep #'car 'compiled-function) (typep (compile nil '(lambda (x) x)) 'compiled-function))
