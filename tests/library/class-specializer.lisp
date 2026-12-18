;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; A DEFMETHOD specializer may be the class itself, as #.(CLASS-OF ...)
;;; reads it (SBCL accepts it; serapeum's threads.lisp uses it), and a
;;; named class may appear as a literal. EVAL puts the class objects into
;;; the forms, since this runner reads its input without #. evaluation.
(progn (defgeneric cs-g (x))
       (eval `(defmethod cs-g ((x ,(find-class 'integer))) :integer))
       (eval `(defmethod cs-g ((x ,(class-of "s"))) :string))
       (defmethod cs-g ((x t)) :other)
       t)
(list (cs-g 1) (cs-g "abc") (cs-g 'sym))
(eval `(list (eq ',(find-class 'integer) (find-class 'integer))
             (class-name ',(find-class 'cons))))
