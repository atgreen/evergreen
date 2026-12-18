;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; NO-APPLICABLE-METHOD is a standard generic function (CLHS 7.6.6):
;;; dispatch calls it when no method applies, its standard method signals
;;; an ERROR, and a user method may return values for the call.
;;; serapeum calls (NO-APPLICABLE-METHOD #'NO-APPLICABLE-METHOD (LIST 1)).
(list (and (fboundp 'no-applicable-method) t)
      (typep #'no-applicable-method 'generic-function)
      (handler-case (progn (no-applicable-method #'no-applicable-method (list 1)) :returned)
        (error () :error)))
(progn (defgeneric nam-one (x)) (defmethod nam-one ((x integer)) :integer)
       (defgeneric nam-two (x y)) (defmethod nam-two ((x integer) (y integer)) :integers)
       (defgeneric nam-three (x y z)) (defmethod nam-three ((x integer) y z) :integer)
       t)
(flet ((kind (thunk) (handler-case (funcall thunk) (error () :error))))
  (list (kind (lambda () (nam-one "s"))) (kind (lambda () (nam-two 1 "s")))
        (kind (lambda () (nam-three "s" 2 3))) (nam-one 1) (nam-two 1 2)))
(progn (defmethod no-applicable-method ((gf (eql #'nam-one)) &rest arguments)
         (list :no-method arguments))
       t)
(list (nam-one "s") (nam-one 1)
      (handler-case (nam-two 1 "s") (error () :error)))
