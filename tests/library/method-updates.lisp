;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (ensure-generic-function 'fresh-gf) (defmethod fresh-gf (x y &key z) (list x y z)) (fresh-gf 1 2 :z 3))
(progn (defgeneric prefer (x y) (:method ((x symbol) y) :first) (:method (x (y symbol)) :second)) t)
(let ((f #'prefer)) (list (funcall f 'a 'b) (eq f (ensure-generic-function 'prefer :lambda-list '(x y) :argument-precedence-order '(y x))) (funcall f 'a 'b)))
(handler-case (ensure-generic-function 'prefer :lambda-list '(x)) (error () :incongruent))
(eq #'prefer (ensure-generic-function 'prefer :generic-function-class (find-class 'standard-generic-function)))
(progn (defgeneric take-method (x)) (defgeneric give-method (x) (:method ((x integer)) :given)) t)
(let ((m (find-method #'give-method nil (list (find-class 'integer))))) (handler-case (add-method #'take-method m) (error () :attached)))
(let ((m (find-method #'give-method nil (list (find-class 'integer))))) (remove-method #'give-method m) (add-method #'take-method m) (take-method 7))
(progn (defgeneric need-key (x &key) (:method (x &key y) y)) (defgeneric no-key (x)) t)
(let ((m (find-method #'need-key nil (list (find-class t))))) (remove-method #'need-key m) (handler-case (add-method #'no-key m) (error () :incongruent)))
(progn (defparameter *list-a* (list 1)) (defparameter *list-b* (list 1)) (defmethod distinguish ((x (eql *list-a*))) :a) (defmethod distinguish ((x (eql *list-b*))) :b) (list (distinguish *list-a*) (distinguish *list-b*)))
(progn (defgeneric only-values (x) (:method-combination append) (:method append (x) (values (list x) :ignored))) (multiple-value-list (only-values 1)))
